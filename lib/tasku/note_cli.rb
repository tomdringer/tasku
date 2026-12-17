# frozen_string_literal: true

require "shellwords"
require "tmpdir"
require "fileutils"
require_relative "note"
require_relative "note_file"

module Tasku
  module CLI
    class NoteApp < Thor
      def self.exit_on_failure?
        true
      end

      desc "add [HEADLINE]", "Create a note (opens $EDITOR unless --body is given or text is piped in)"
      long_desc <<~DESC
        Creates a markdown note. Link it to a project with --project (a code
        like MDO, or a project name) and optionally to a task with --task
        (42 or MDO-42). A note linked to a task takes the task's project.

        Without --body, the note opens in $EDITOR with a short header for its
        details. Text piped in becomes the body:

          cat release.md | tasku note add "Release checklist" -p MDO
      DESC
      option :project, type: :string,  aliases: "-p", desc: "Project code (MDO) or name"
      option :task,    type: :string,  aliases: "-t", desc: "Task ID to link (42 or MDO-42)"
      option :tags,    type: :string,  desc: "Tags (comma-separated)"
      option :body,    type: :string,  aliases: "-b", desc: "Note body (markdown)"
      option :pin,     type: :boolean, desc: "Pin the note to the top of the list"
      def add(headline = nil)
        ensure_enabled!

        fields = {
          "headline" => headline,
          "project"  => options[:project],
          "task"     => options[:task],
          "tags"     => options[:tags],
          "pinned"   => options[:pin] || false
        }

        piped = $stdin.tty? ? nil : $stdin.read
        piped = nil if piped&.strip&.empty?

        if options[:body] || piped
          body = options[:body] || piped
          note = save_note(Note.new, fields, body)
          return render_saved(note, "created") if note

          exit 1
        end

        fields["project"] = resolve_project(fields["project"]) || fields["project"]
        fields["task"]    = task_label_for(fields["task"]) || fields["task"]
        text = NoteFile.render(fields, "")

        note = edit_in_editor(text, "new-note.md") do |edited|
          parsed_fields, body = NoteFile.parse(edited)
          if parsed_fields["headline"].to_s.strip.empty? && body.strip.empty?
            puts pastel.yellow("  Add cancelled.")
            :cancel
          else
            save_note(Note.new, parsed_fields, body)
          end
        end
        render_saved(note, "created") if note.is_a?(Note)
      end

      desc "list", "List notes"
      option :project, type: :string, aliases: "-p", desc: "Filter by project code or name"
      option :task,    type: :string, aliases: "-t", desc: "Filter by linked task (42 or MDO-42)"
      option :tag,     type: :string, desc: "Filter by tag"
      def list
        ensure_enabled!

        notes = Note.dataset
        if options[:project]
          code = resolve_project(options[:project]) or abort pastel.red("  Unknown project '#{options[:project]}'.")
          notes = notes.where(project_code: code)
        end
        if options[:task]
          task = find_task(options[:task])
          notes = notes.where(task_uuid: task.uuid)
        end
        notes = notes.order(Sequel.desc(:pinned), Sequel.desc(:updated_at)).all
        notes = notes.select { |n| n.tag_list.map(&:downcase).include?(options[:tag].downcase) } if options[:tag]

        if notes.empty?
          puts pastel.yellow("  No notes found.")
          return
        end

        colours  = project_colours
        id_width = notes.map { |n| n.id.to_s.length }.max + 1
        puts ""
        notes.each do |note|
          pin   = note.pinned? ? pastel.yellow("▲") : " "
          id    = pastel.dim("##{note.id}".ljust(id_width))
          code  = coloured(note.project_code || "—", colours[note.project_code]).then { |c| c + " " * (3 - (note.project_code || "—").length) }
          extra = []
          extra << task_label(note.task) if note.task
          extra << note.tag_list.join(", ") unless note.tag_list.empty?
          extra << note.updated_at.localtime.strftime("%-d %b") if note.updated_at
          puts "  #{pin} #{id} #{code}  #{pastel.bold(note.headline)}  #{pastel.dim(extra.join(" · "))}"
        end
        puts ""
        puts pastel.dim("  #{notes.size} #{notes.size == 1 ? "note" : "notes"}")
        puts ""
      end

      desc "show ID", "Show a note, with its markdown rendered"
      option :raw, type: :boolean, desc: "Print the raw markdown body only"
      def show(id)
        ensure_enabled!
        note = find_note(id)

        if options[:raw]
          puts note.body.to_s
          return
        end

        meta = []
        if note.project
          meta << "#{coloured(note.project_code, note.project.colour)} #{note.project.name}"
        end
        meta << "task #{task_label(note.task)} #{note.task.name}" if note.task
        meta << note.tag_list.join(", ") unless note.tag_list.empty?
        meta << "updated #{note.updated_at.localtime.strftime("%-d %b %Y %H:%M")}" if note.updated_at

        puts ""
        puts "  #{note.pinned? ? pastel.yellow("▲ ") : ""}#{pastel.bold(note.headline)}  #{pastel.dim("##{note.id} · #{note.file_name}")}"
        puts "  #{pastel.dim(meta.join("  │  "))}" unless meta.empty?
        puts pastel.dim("  #{"─" * 60}")
        puts ""
        body = note.body.to_s.strip
        if body.empty?
          puts pastel.dim("  (empty — `tasku note edit #{note.id}` to write it)")
        else
          puts render_markdown(body).gsub(/^/, "  ")
        end
        puts ""
      end

      desc "edit ID", "Edit a note in $EDITOR"
      def edit(id)
        ensure_enabled!
        note = find_note(id)

        fields = {
          "headline"  => note.headline,
          "project"   => note.project_code,
          "task"      => note.task ? task_label(note.task) : nil,
          "tags"      => note.tags,
          "pinned"    => note.pinned?,
          "file_name" => note.file_name
        }
        original = NoteFile.render(fields, note.body.to_s)

        result = edit_in_editor(original, note.file_name) do |edited|
          if edited == original
            puts pastel.dim("  No changes.")
            :cancel
          else
            parsed_fields, body = NoteFile.parse(edited)
            save_note(note, parsed_fields, body)
          end
        end
        render_saved(result, "updated") if result.is_a?(Note)
      end

      desc "delete ID", "Delete a note"
      option :force, type: :boolean, aliases: "-f", desc: "Skip confirmation"
      def delete(id)
        ensure_enabled!
        note = find_note(id)

        unless options[:force]
          return unless TTY::Prompt.new.yes?(pastel.red("Delete note ##{note.id} (#{note.headline})?"))
        end

        note.soft_delete
        puts pastel.red("  ✗ Note ##{note.id} deleted") + " — #{note.headline}"
      end

      no_commands do
        def pastel
          @pastel ||= Pastel.new
        end

        def ensure_enabled!
          return if Tasku::Config.notes_enabled?

          abort pastel.yellow("  Notes are turned off. Turn them on with `tasku config set notes on`.")
        end

        def find_note(id)
          Note[id.to_s.delete_prefix("#").to_i] or abort pastel.red("  Note ##{id} not found.")
        end

        # Accepts 42, #42 or MDO-42.
        def find_task(value)
          id = value.to_s[/(\d+)\z/, 1]
          (id && Task[id.to_i]) or abort pastel.red("  Task #{value} not found.")
        end

        # A project code or name → its code; nil if blank or unknown.
        def resolve_project(value)
          value = value.to_s.strip
          return nil if value.empty?

          proj = Project.first(code: Project.normalise_code(value)) ||
                 Project[value] ||
                 Project.where(Sequel.function(:lower, :name) => value.downcase).first
          proj&.code
        end

        def task_label(task)
          task.code && !task.code.empty? ? "#{task.code}-#{task.id}" : "##{task.id}"
        end

        def task_label_for(value)
          return nil if value.to_s.strip.empty?

          id = value.to_s[/(\d+)\z/, 1]
          task = id && Task[id.to_i]
          task && task_label(task)
        end

        def project_code_for_task(task)
          (task.project && Project[task.project]&.code) || (task.code unless task.code.to_s.empty?)
        end

        # Applies header fields and body to a note and saves it. Returns the
        # note, or nil after printing what's wrong.
        def save_note(note, fields, body)
          project_value = fields["project"].to_s.strip
          code = resolve_project(project_value)
          if !project_value.empty? && code.nil?
            puts pastel.red("  Unknown project '#{project_value}'. Run `tasku projects` to see codes.")
            return nil
          end

          task = nil
          unless fields["task"].to_s.strip.empty?
            id = fields["task"].to_s[/(\d+)\z/, 1]
            task = id && Task[id.to_i]
            unless task
              puts pastel.red("  Task #{fields["task"]} not found.")
              return nil
            end

            task_code = project_code_for_task(task)
            if code && task_code && code != task_code
              puts pastel.red("  Task #{task_label(task)} belongs to #{task_code}, not #{code}.")
              return nil
            end
            code ||= task_code
          end

          note.set(
            headline:     fields["headline"].to_s,
            body:         normalise_body(body),
            project_code: code,
            task_uuid:    task&.uuid,
            tags:         fields["tags"].to_s,
            pinned:       fields["pinned"] ? 1 : 0
          )
          note.file_name = fields["file_name"] if fields.key?("file_name")

          note.save
          note
        rescue Sequel::ValidationFailed => e
          puts pastel.red("  #{e.message.sub(/\A./, &:upcase)}.")
          nil
        end

        # No leading blank lines; one trailing newline, so text added later
        # in an editor starts on its own line.
        def normalise_body(body)
          text = body.to_s.sub(/\A\s*\n/, "").rstrip
          text.empty? ? "" : "#{text}\n"
        end

        # Opens text in $EDITOR. The block gets the edited text and returns a
        # note (saved), :cancel, or nil (not saved: offer to edit again).
        def edit_in_editor(text, file_name)
          dir  = Dir.mktmpdir("tasku-note-")
          path = File.join(dir, file_name)
          File.write(path, text)
          editor = Shellwords.split(ENV["VISUAL"] || ENV["EDITOR"] || "vi")

          loop do
            unless system(*editor, path)
              puts pastel.red("  The editor (#{editor.join(" ")}) exited with an error.")
              puts pastel.dim("  Your text is kept at #{path}")
              return nil
            end

            begin
              result = yield File.read(path)
            rescue NoteFile::ParseError => e
              puts pastel.red("  Couldn't read the note: #{e.message}.")
              result = nil
            end

            if result
              FileUtils.rm_rf(dir)
              return result
            end

            unless TTY::Prompt.new.yes?("Edit again?")
              puts pastel.dim("  Not saved. Your text is kept at #{path}")
              return nil
            end
          end
        end

        def render_saved(note, verb)
          label = note.project_code ? "#{note.project_code} " : ""
          puts pastel.green("  ✓ Note ##{note.id} #{verb}") + " — #{label}#{pastel.bold(note.headline)}"
        end

        def render_markdown(body)
          require "tty-markdown"
          width = [(IO.console&.winsize&.last || 80) - 4, 100].min
          TTY::Markdown.parse(body, width: width)
        rescue LoadError, StandardError
          body
        end

        def project_colours
          Project.all.each_with_object({}) { |p, h| h[p.code] = p.colour if p.code }
        end

        def coloured(text, hex)
          return pastel.bold(text) unless hex.to_s.match?(/\A#[0-9A-Fa-f]{6}\z/)

          r, g, b = hex.delete("#").scan(/../).map { |c| c.to_i(16) }
          "\e[1;38;2;#{r};#{g};#{b}m#{text}\e[0m"
        end
      end
    end
  end
end

# frozen_string_literal: true

require "time"
require "securerandom"
require_relative "database"

module Tasku
  # Builds the upload for `tasku cloud sync` and applies the server's reply.
  #
  # Sync protocol version 2:
  #   - only tasks changed locally (sync_dirty = 1) go up, including
  #     deletions; the first v2 sync on a machine ("full") sends everything
  #   - the server sends back only what changed since last_synced_at,
  #     including deletions
  #   - projects carry uuid and code; the server's uuid wins
  #   - notes sync the same way as tasks. The server may decline notes over
  #     the account's limit: it lists them in `notes_skipped` and gives the
  #     limit in `notes_limit`. Declined notes stay marked for the next sync
  #
  # Everything pulled from the server is written straight to the tables with
  # sync_dirty = 0, so it never counts as a local change.
  module CloudSync
    VERSION = 2
    HEX = /\A#[0-9A-Fa-f]{6}\z/

    Result = Struct.new(:created, :updated, :deleted, :conflicts, :projects,
                        :notes_created, :notes_updated, :notes_deleted, :note_conflicts,
                        :notes_skipped, :notes_limit, keyword_init: true)

    module_function

    def db
      Database.db
    end

    # Tasks to upload. A full sync sends every row, live or deleted.
    def outgoing_task_rows(full:)
      rows = db[:tasks]
      rows = rows.where(sync_dirty: 1) unless full
      rows.all
    end

    # Notes to upload. None while notes are turned off.
    def outgoing_note_rows(full:)
      return [] unless Config.notes_enabled?

      rows = db[:notes]
      rows = rows.where(sync_dirty: 1) unless full
      rows.all
    end

    def payload(task_rows, note_rows = [], last_synced_at:, full:)
      {
        sync_version:   VERSION,
        full:           full,
        last_synced_at: last_synced_at&.utc&.iso8601(6),
        tasks:          task_rows.map { |row| serialize_task(row) },
        notes:          note_rows.map { |row| serialize_note(row) },
        projects:       db[:projects].all.map { |p| serialize_project(p) }
      }
    end

    def serialize_task(row)
      {
        uuid:            row[:uuid],
        name:            row[:name],
        description:     row[:description],
        project:         row[:project],
        category:        row[:category],
        start_day:       row[:start_day]&.iso8601,
        due_day:         row[:due_day]&.iso8601,
        code:            row[:code],
        priority:        row[:priority],
        status:          row[:status],
        tags:            row[:tags],
        estimated_hours: row[:estimated_hours],
        updated_at:      row[:updated_at]&.utc&.iso8601(6),
        created_at:      row[:created_at]&.utc&.iso8601(6),
        deleted_at:      row[:deleted_at]&.utc&.iso8601(6)
      }
    end

    def serialize_note(row)
      {
        uuid:         row[:uuid],
        file_name:    row[:file_name],
        headline:     row[:headline],
        body:         row[:body],
        project_code: row[:project_code],
        task_uuid:    row[:task_uuid],
        tags:         row[:tags],
        pinned:       row[:pinned].to_i == 1,
        updated_at:   row[:updated_at]&.utc&.iso8601(6),
        created_at:   row[:created_at]&.utc&.iso8601(6),
        deleted_at:   row[:deleted_at]&.utc&.iso8601(6)
      }
    end

    def serialize_project(row)
      { uuid: row[:uuid], name: row[:name], code: row[:code], colour: row[:colour] }
    end

    # The server has these now. A row edited again while the sync was running
    # has a different updated_at, so it stays marked for the next sync.
    def mark_pushed(task_rows, note_rows = [], skipped_note_uuids: [])
      task_rows.each do |row|
        db[:tasks].where(id: row[:id], updated_at: row[:updated_at]).update(sync_dirty: 0)
      end
      skipped = skipped_note_uuids.to_a
      note_rows.each do |row|
        next if skipped.include?(row[:uuid])

        db[:notes].where(id: row[:id], updated_at: row[:updated_at]).update(sync_dirty: 0)
      end
    end

    # Projects first, so a renamed project exists before its tasks arrive.
    def apply(body)
      result = Result.new(created: 0, updated: 0, deleted: 0, conflicts: 0, projects: 0,
                          notes_created: 0, notes_updated: 0, notes_deleted: 0, note_conflicts: 0,
                          notes_skipped: Array(body["notes_skipped"]), notes_limit: body["notes_limit"])
      db.transaction do
        Array(body["projects"]).each { |sp| result.projects += 1 if apply_project(sp) }
        Array(body["tasks"]).each { |st| apply_task(st, result) }
        Array(body["notes"]).each { |sn| apply_note(sn, result) }
      end
      result
    end

    # -- projects --------------------------------------------------------------

    def apply_project(sp)
      name = sp["name"].to_s.strip
      return false if name.empty?

      projects = db[:projects]
      local = (sp["uuid"] && projects.first(uuid: sp["uuid"])) || projects.first(name: name)

      if local.nil?
        code = free_code(sp["code"], nil)
        projects.insert(name: name, uuid: sp["uuid"] || SecureRandom.uuid,
                        colour: (sp["colour"] if sp["colour"].to_s.match?(HEX)), code: code)
        return true
      end

      changes = {}
      changes[:uuid]   = sp["uuid"] if sp["uuid"] && local[:uuid] != sp["uuid"] && projects.where(uuid: sp["uuid"]).empty?
      changes[:colour] = sp["colour"] if sp["colour"].to_s.match?(HEX) && local[:colour] != sp["colour"]
      if local[:code].nil? && (code = free_code(sp["code"], local[:name]))
        changes[:code] = code
      end

      renamed = name != local[:name] && projects.where(name: name).empty?
      changes[:name] = name if renamed

      return false if changes.empty?

      projects.where(name: local[:name]).update(changes)
      db[:tasks].where(project: local[:name]).update(project: name) if renamed
      true
    end

    # A code from the server, unless another local project already owns it.
    def free_code(code, own_name)
      value = code.to_s.strip.upcase[0, 3]
      return nil if value.nil? || value.empty?

      owner = db[:projects].first(code: value)
      owner && owner[:name] != own_name ? nil : value
    end

    # -- tasks -----------------------------------------------------------------

    def apply_task(st, result)
      return unless st["uuid"]

      # Conflict copies live server-side; the user resolves them on the web.
      if st["conflict"]
        result.conflicts += 1
        return
      end

      tasks = db[:tasks]
      local = tasks.first(uuid: st["uuid"])

      if st["deleted_at"]
        return if local.nil? || local[:deleted_at]

        tasks.where(id: local[:id]).update(deleted_at: parse_time(st["deleted_at"]) || Time.now.utc, sync_dirty: 0)
        result.deleted += 1
        return
      end

      server_updated = parse_time(st["updated_at"])

      if local.nil?
        tasks.insert(task_columns(st).merge(
          uuid:       st["uuid"],
          created_at: parse_time(st["created_at"]) || Time.now.utc,
          updated_at: server_updated || Time.now.utc,
          sync_dirty: 0
        ))
        result.created += 1
        return
      end

      # A local deletion is final, as on the server.
      return if local[:deleted_at]

      local_updated = local[:updated_at]&.utc
      return unless server_updated && local_updated && server_updated > local_updated

      # Keep the server's updated_at exactly, so the task doesn't look newer
      # locally and go back up on the next sync.
      tasks.where(id: local[:id]).update(task_columns(st).merge(updated_at: server_updated, sync_dirty: 0))
      result.updated += 1
    end

    # -- notes -----------------------------------------------------------------

    # Same rules as tasks. Incoming notes are stored even while notes are
    # turned off, so nothing is lost if they're turned back on.
    def apply_note(sn, result)
      return unless sn["uuid"]

      if sn["conflict"]
        result.note_conflicts += 1
        return
      end

      notes = db[:notes]
      local = notes.first(uuid: sn["uuid"])

      if sn["deleted_at"]
        return if local.nil? || local[:deleted_at]

        notes.where(id: local[:id]).update(deleted_at: parse_time(sn["deleted_at"]) || Time.now.utc, sync_dirty: 0)
        result.notes_deleted += 1
        return
      end

      server_updated = parse_time(sn["updated_at"])

      if local.nil?
        notes.insert(note_columns(sn, nil).merge(
          uuid:       sn["uuid"],
          created_at: parse_time(sn["created_at"]) || Time.now.utc,
          updated_at: server_updated || Time.now.utc,
          sync_dirty: 0
        ))
        result.notes_created += 1
        return
      end

      return if local[:deleted_at]

      local_updated = local[:updated_at]&.utc
      return unless server_updated && local_updated && server_updated > local_updated

      notes.where(id: local[:id]).update(note_columns(sn, local[:id]).merge(updated_at: server_updated, sync_dirty: 0))
      result.notes_updated += 1
    end

    def note_columns(sn, own_id)
      code = sn["project_code"].to_s.strip.upcase[0, 3]
      code = nil if code.empty?
      {
        file_name:    free_file_name(sn["file_name"], sn["headline"], code, own_id),
        headline:     sn["headline"].to_s,
        body:         sn["body"],
        project_code: code,
        task_uuid:    sn["task_uuid"],
        tags:         sn["tags"],
        pinned:       [true, "true", 1, "1"].include?(sn["pinned"]) ? 1 : 0
      }
    end

    # File names are unique per project locally; a pulled note that clashes
    # with a different local note gets -2, -3…
    def free_file_name(name, headline, code, own_id)
      base = name.to_s.strip.empty? ? "#{slug(headline)}.md" : name.to_s.strip
      stem = base.sub(/\.md\z/, "")
      candidate = base
      n = 1
      loop do
        clash = db[:notes].where(project_code: code, file_name: candidate, deleted_at: nil)
        clash = clash.exclude(id: own_id) if own_id
        return candidate if clash.empty?

        n += 1
        candidate = "#{stem}-#{n}.md"
      end
    end

    def slug(text)
      value = text.to_s.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-|-\z/, "")[0, 60].to_s.sub(/-\z/, "")
      value.empty? ? "note" : value
    end

    def task_columns(st)
      {
        name:            st["name"],
        description:     st["description"],
        project:         st["project"],
        category:        st["category"],
        start_day:       st["start_day"] ? Date.parse(st["start_day"]) : nil,
        due_day:         st["due_day"]   ? Date.parse(st["due_day"])   : nil,
        code:            st["code"],
        priority:        st["priority"] || "none",
        status:          st["status"]   || "todo",
        tags:            st["tags"],
        estimated_hours: st["estimated_hours"]
      }
    end

    def parse_time(value)
      return nil if value.nil? || value.to_s.empty?

      Time.parse(value.to_s).utc
    rescue ArgumentError, TypeError
      nil
    end
  end
end

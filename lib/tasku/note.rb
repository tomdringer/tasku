# frozen_string_literal: true

require_relative "database"
require_relative "project"
require_relative "task"
require "securerandom"

module Tasku
  # A markdown note, grouped with tasks by project code and optionally linked
  # to one task. Like tasks, deleted notes stay in the table so the deletion
  # can sync; the model only sees live notes.
  class Note < Sequel::Model(Database.db[:notes].where(deleted_at: nil))
    plugin :timestamps, update_on_create: true

    # A safety limit, the same on every plan: about 15,000 words.
    MAX_BODY_BYTES = 100_000

    def self.slug(text)
      value = text.to_s.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-|-\z/, "")[0, 60].to_s.sub(/-\z/, "")
      value.empty? ? "note" : value
    end

    def before_create
      super
      self.uuid ||= SecureRandom.uuid
    end

    def before_validation
      super
      self.headline     = headline.to_s.strip
      self.project_code = Project.normalise_code(project_code)
      self.tags         = tags.to_s.split(",").map(&:strip).reject(&:empty?).join(", ")
      self.tags         = nil if tags.empty?
      self.pinned       = pinned ? 1 : 0 unless pinned.is_a?(Integer)
      self.file_name    = normalise_file_name(file_name) if file_name && !file_name.to_s.strip.empty?
      self.file_name    = unique_file_name if file_name.nil? || file_name.to_s.strip.empty?
    end

    # Every local change marks the note for the next cloud sync.
    def before_save
      super
      self.sync_dirty = 1
    end

    def validate
      super
      errors.add(:headline, "cannot be empty") if headline.empty?
      if body && body.bytesize > MAX_BODY_BYTES
        errors.add(:body, "is #{body.bytesize / 1000} KB; the limit is #{MAX_BODY_BYTES / 1000} KB per note")
      end
      if project_code && project.nil?
        errors.add(:project, "#{project_code} doesn't exist (run `tasku projects` to see codes)")
      end
      if task_uuid && task.nil?
        errors.add(:task, "no longer exists")
      end
      if file_name_taken?(file_name)
        errors.add(:file_name, "#{file_name} is already used by another note#{project_code ? " in #{project_code}" : ""}")
      end
    end

    def project
      project_code && Project.first(code: project_code)
    end

    def task
      task_uuid && Task.first(uuid: task_uuid)
    end

    def pinned?
      pinned.to_i == 1
    end

    def tag_list
      (tags || "").split(",").map(&:strip).reject(&:empty?)
    end

    # Hides the note everywhere and syncs the deletion to Tasku Cloud.
    def soft_delete
      update(deleted_at: Time.now.utc)
    end

    private

    def normalise_file_name(name)
      base = File.basename(name.to_s.strip, ".md")
      "#{self.class.slug(base)}.md"
    end

    def unique_file_name
      base = self.class.slug(headline)
      candidate = "#{base}.md"
      n = 1
      while file_name_taken?(candidate)
        n += 1
        candidate = "#{base}-#{n}.md"
      end
      candidate
    end

    def file_name_taken?(name)
      others = self.class.where(project_code: project_code, file_name: name)
      others = others.exclude(id: id) if id
      !others.empty?
    end
  end
end

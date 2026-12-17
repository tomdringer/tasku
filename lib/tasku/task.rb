# frozen_string_literal: true

require_relative "database"
require_relative "project"
require "securerandom"

module Tasku
  # The model only sees live tasks. Deleted tasks stay in the table (so the
  # deletion can sync) and are reached through Database.db[:tasks].
  class Task < Sequel::Model(Database.db[:tasks].where(deleted_at: nil))
    plugin :timestamps, update_on_create: true

    VALID_PRIORITIES = %w[none low medium high urgent].freeze
    VALID_STATUSES = %w[backlog todo in_progress done cancelled archived].freeze

    def before_create
      super
      self.uuid ||= SecureRandom.uuid
    end

    # Every local change marks the task for the next cloud sync. Sync writes
    # what it pulls straight to the table, so pulled changes stay clean.
    def before_save
      super
      self.sync_dirty = 1
    end

    # Hides the task everywhere and syncs the deletion to Tasku Cloud.
    def soft_delete
      update(deleted_at: Time.now.utc)
    end

    def before_validation
      super
      self.code = code.to_s.upcase[0, 3] if code
      adopt_project_code
    end

    def validate
      super
      errors.add(:name, "cannot be empty") if name.nil? || name.strip.empty?
      validate_project_code
      if priority && !VALID_PRIORITIES.include?(priority)
        errors.add(:priority, "must be one of: #{VALID_PRIORITIES.join(', ')}")
      end
      if status && !VALID_STATUSES.include?(status)
        errors.add(:status, "must be one of: #{VALID_STATUSES.join(', ')}")
      end
    end

    # Makes sure the task's project has a row, and gives a project with no
    # code the code of its first task.
    def after_save
      super
      return if project_name.nil?

      proj = Project[project_name] || Project.create(name: project_name)
      return if proj.code || code.nil? || code.empty?
      return if Project.first(code: code)

      proj.update(code: code)
    end

    def tag_list
      (tags || "").split(",").map(&:strip).reject(&:empty?)
    end

    def overdue?
      return false unless due_day
      due_day < Date.today && !%w[done cancelled].include?(status)
    end

    private

    def project_name
      value = project.to_s.strip
      value.empty? ? nil : value
    end

    def project_record
      project_name && Project[project_name]
    end

    # A task takes its project's code when it has none, or when it moves to
    # another project without being given a new code.
    def adopt_project_code
      proj_code = project_record&.code
      return unless proj_code

      moved = !new? && changed_columns.include?(:project) && !changed_columns.include?(:code)
      self.code = proj_code if code.nil? || code.empty? || moved
    end

    def validate_project_code
      return if code.nil? || code.empty?

      proj = project_record
      if proj&.code && proj.code != code
        errors.add(:code, "must be #{proj.code}, the code for project '#{proj.name}'")
        return
      end

      owner = Project.exclude(name: project_name.to_s).first(code: code)
      errors.add(:code, "#{code} is already used by project '#{owner.name}'") if owner
    end
  end

end

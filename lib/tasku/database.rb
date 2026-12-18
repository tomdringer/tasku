# frozen_string_literal: true

require "sequel"
require "fileutils"
require "securerandom"

module Tasku
  module Database
    DB_DIR = File.join(Dir.home, ".tasku")
    DB_PATH = File.join(DB_DIR, "tasks.db")

    def self.connect
      FileUtils.mkdir_p(DB_DIR)
      # Treat all stored datetime strings as UTC so comparisons with
      # cloud timestamps (which are always UTC) stay consistent.
      Sequel.database_timezone = :utc
      @db = Sequel.sqlite(DB_PATH)
      Sequel::Model.db = @db
      migrate
      @db
    end

    def self.db
      @db || connect
    end

    def self.migrate
      db.create_table? :tasks do
        primary_key :id
        String :name, null: false
        File :description
        String :project
        String :category
        Date :start_day
        Date :due_day
        String :model_name
        String :code
        String :priority, default: "none"
        String :status, default: "todo"
        String :tags
        Float :estimated_hours
        DateTime :created_at, default: Sequel::CURRENT_TIMESTAMP
        DateTime :updated_at, default: Sequel::CURRENT_TIMESTAMP
      end

      if db.table_exists?(:tasks) && !db.schema(:tasks).map(&:first).include?(:code)
        db.alter_table(:tasks) { add_column :code, String }
      end

      if db.table_exists?(:tasks) && !db.schema(:tasks).map(&:first).include?(:uuid)
        db.alter_table(:tasks) { add_column :uuid, String }
        # Backfill existing tasks with UUIDs
        db[:tasks].where(uuid: nil).each do |row|
          db[:tasks].where(id: row[:id]).update(uuid: SecureRandom.uuid)
        end
      end

      task_columns = db.schema(:tasks).map(&:first)
      # Soft delete: deleted tasks stay as rows so the deletion can sync
      db.alter_table(:tasks) { add_column :deleted_at, DateTime } unless task_columns.include?(:deleted_at)
      # 1 = changed locally and not yet sent to Tasku Cloud. Starts at 1 so
      # existing tasks go up on the first sync after upgrading.
      db.alter_table(:tasks) { add_column :sync_dirty, Integer, default: 1, null: false } unless task_columns.include?(:sync_dirty)

      db.create_table? :projects do
        String :name, primary_key: true
        String :colour
      end

      project_columns = db.schema(:projects).map(&:first)
      db.alter_table(:projects) { add_column :code, String } unless project_columns.include?(:code)
      db.alter_table(:projects) { add_column :uuid, String } unless project_columns.include?(:uuid)

      db.transaction { backfill_projects }
      indexes = db.indexes(:projects)
      db.add_index :projects, :code, unique: true unless indexes.key?(:projects_code_index)
      db.add_index :projects, :uuid, unique: true unless indexes.key?(:projects_uuid_index)

      db.create_table? :notes do
        primary_key :id
        String :uuid, null: false, unique: true
        String :file_name, null: false
        String :headline, null: false
        String :body, text: true
        String :project_code
        String :task_uuid
        String :tags
        Integer :pinned, default: 0, null: false
        DateTime :created_at
        DateTime :updated_at
        DateTime :deleted_at
        Integer :sync_dirty, default: 1, null: false
        index :project_code
        index :task_uuid
      end
    end

    # Keeps the projects table in step with tasks. Runs on every connect so
    # rows written directly by cloud sync are picked up too.
    #   - every project named by a task gets a projects row
    #   - every project gets a uuid
    #   - a project without a code takes the code its tasks use most,
    #     unless another project already owns that code
    def self.backfill_projects
      projects = db[:projects]

      task_projects = db[:tasks].exclude(project: nil).exclude(project: "").distinct.select_map(:project)
      (task_projects - projects.select_map(:name)).each do |name|
        projects.insert(name: name, uuid: SecureRandom.uuid)
      end

      projects.where(uuid: nil).select_map(:name).each do |name|
        projects.where(name: name).update(uuid: SecureRandom.uuid)
      end

      projects.where(code: nil).select_map(:name).each do |name|
        code = db[:tasks]
               .where(project: name).exclude(code: nil).exclude(code: "")
               .group(:code).order(Sequel.desc(Sequel.function(:count).*)).get(:code)
        next unless code
        next if projects.where(code: code).count.positive?

        projects.where(name: name).update(code: code)
      end
    end
  end
end

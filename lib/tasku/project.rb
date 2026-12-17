# frozen_string_literal: true

require_relative "database"
require "securerandom"

module Tasku
  class Project < Sequel::Model(:projects)
    unrestrict_primary_key

    def self.colour_map
      all.each_with_object({}) { |p, h| h[p.name] = p.colour }
    end

    def self.code_map
      all.each_with_object({}) { |p, h| h[p.name] = p.code }
    end

    # Normalises a code the same way tasks do: upper case, max 3 characters.
    def self.normalise_code(code)
      value = code.to_s.strip.upcase[0, 3]
      value.nil? || value.empty? ? nil : value
    end

    def before_create
      super
      self.uuid ||= SecureRandom.uuid
    end

    def before_validation
      super
      self.code = self.class.normalise_code(code)
    end

    def validate
      super
      return unless code

      owner = self.class.exclude(name: name).first(code: code)
      errors.add(:code, "#{code} is already used by project '#{owner.name}'") if owner
    end
  end
end

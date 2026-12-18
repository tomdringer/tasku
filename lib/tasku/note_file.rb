# frozen_string_literal: true

require "yaml"

module Tasku
  # The text a note is edited as in $EDITOR: a YAML front-matter header with
  # the note's details, then the markdown body.
  #
  #   ---
  #   headline: Release checklist
  #   project: MDO
  #   task: MDO-42
  #   tags: release, docs
  #   pinned: false
  #   file_name: release-checklist.md
  #   ---
  #   The markdown body…
  module NoteFile
    class ParseError < StandardError; end

    FIELDS = %w[headline project task tags pinned file_name].freeze

    module_function

    def render(fields, body)
      header = FIELDS.map { |key| "#{key}: #{scalar(fields[key])}" }.join("\n")
      "---\n#{header}\n---\n#{body}"
    end

    # Returns [fields, body]. A file without a header is all body.
    def parse(text)
      text = text.to_s.sub(/\A﻿/, "")
      match = text.match(/\A---[ \t]*\r?\n(.*?)\r?\n---[ \t]*(?:\r?\n|\z)(.*)\z/m)
      return [{}, text] unless match

      data = YAML.safe_load(match[1], permitted_classes: [], aliases: false) || {}
      raise ParseError, "the header must be a list of `key: value` lines" unless data.is_a?(Hash)

      unknown = data.keys.map(&:to_s) - FIELDS
      raise ParseError, "unknown field#{"s" if unknown.size > 1} in header: #{unknown.join(", ")}" unless unknown.empty?

      fields = data.transform_keys(&:to_s).transform_values { |v| v.is_a?(String) ? v.strip : v }
      fields["pinned"] = truthy?(fields["pinned"]) if fields.key?("pinned")
      fields["tags"]   = Array(fields["tags"]).join(", ") if fields["tags"].is_a?(Array)
      [fields, match[2].to_s]
    rescue Psych::SyntaxError => e
      raise ParseError, "the header isn't valid YAML (#{e.problem || e.message})"
    end

    def scalar(value)
      return "" if value.nil?
      return value.to_s if value == true || value == false

      value.to_s.to_yaml.sub(/\A--- ?/, "").sub(/\n(\.\.\.\n)?\z/, "")
    end

    def truthy?(value)
      [true, "true", "yes", "on", "1", 1].include?(value.is_a?(String) ? value.downcase : value)
    end
  end
end

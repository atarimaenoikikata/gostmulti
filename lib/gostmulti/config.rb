# frozen_string_literal: true

require "yaml"

module Gostmulti
  # Parsed, validated and normalized user configuration.
  class Config
    def self.parse(yaml_string, env: ENV)
      unless yaml_string.is_a?(String)
        raise Error, "configuration must be a string"
      end

      raw = begin
        Psych.safe_load(
          yaml_string,
          permitted_classes: [Symbol],
          permitted_symbols: [],
          aliases: true
        )
      rescue Psych::Exception => e
        raise Error, "invalid YAML: #{e.message}"
      end

      raw = stringify_symbols(raw)
      expanded = EnvExpander.expand(raw, env)
      data = Validator.new(expanded).validate
      new(data)
    end

    def self.load_file(path, env: ENV)
      source = begin
        File.read(path)
      rescue SystemCallError, IOError => e
        raise Error, "cannot read #{path}: #{e.message}"
      end

      parse(source, env: env)
    end

    def self.stringify_symbols(value)
      case value
      when Symbol
        ":#{value}"
      when Array
        value.map { |item| stringify_symbols(item) }
      when Hash
        value.each_with_object({}) do |(key, item), out|
          out[stringify_symbols(key)] = stringify_symbols(item)
        end
      else
        value
      end
    end

    def initialize(data)
      @data = data
    end

    # Returns a normalized plain Hash with symbol keys. For auto mode,
    # http_address and socks_address are present with nil values; for split
    # mode, address is present with a nil value.
    def to_h
      deep_copy(@data)
    end

    private

    def deep_copy(value)
      case value
      when Hash
        value.each_with_object({}) { |(k, v), out| out[k] = deep_copy(v) }
      when Array
        value.map { |v| deep_copy(v) }
      when String
        value.dup
      else
        value
      end
    end
  end
end

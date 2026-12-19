# frozen_string_literal: true

module Gostmulti
  # Recursively expands ${VAR} placeholders in string scalar values.
  module EnvExpander
    PATTERN = /\$\{([A-Za-z_][A-Za-z0-9_]*)\}/

    module_function

    def expand(value, env)
      case value
      when String
        expand_string(value, env)
      when Array
        value.map { |item| expand(item, env) }
      when Hash
        value.each_with_object({}) do |(key, item), out|
          expanded_key = key.is_a?(String) ? expand_string(key, env) : key
          out[expanded_key] = expand(item, env)
        end
      else
        value
      end
    end

    def expand_string(string, env)
      missing = []

      expanded = string.gsub(PATTERN) do
        name = Regexp.last_match(1)
        if env.respond_to?(:key?) && env.key?(name)
          env[name].to_s
        elsif env.is_a?(Hash) && env.key?(name.to_sym)
          env[name.to_sym].to_s
        else
          missing << name
          ""
        end
      end

      unless missing.empty?
        names = missing.uniq
        label = names.length == 1 ? "variable" : "variables"
        raise Error, "undefined environment #{label}: #{names.join(", ")}"
      end

      expanded
    end
  end
end

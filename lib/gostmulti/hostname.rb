# frozen_string_literal: true

require "ipaddr"

module Gostmulti
  # Validation and normalization for route domain/host patterns.
  module Hostname
    MAX_TOTAL_LENGTH = 253
    MAX_LABEL_LENGTH = 63

    module_function

    # Returns [normalized_name, error_message]. Exactly one is nil.
    def validate(raw)
      unless raw.is_a?(String)
        return [nil, "must be a string"]
      end

      if raw.each_byte.any? { |byte| byte > 127 }
        return [nil, "must be ASCII (use punycode for internationalized names): #{raw.inspect}"]
      end

      if raw.start_with?(".")
        return [nil, "leading dot is not allowed (use domains instead): #{raw.inspect}"]
      end

      name = raw.sub(/\.\z/, "").downcase

      if name.include?("*") || name.include?("?")
        return [nil, "wildcards are not allowed: #{raw.inspect}"]
      end

      if raw.include?("://") || name.include?("/")
        return [nil, "schemes and paths are not allowed: #{raw.inspect}"]
      end

      if raw.match?(/\s/) || name.match?(/\s/)
        return [nil, "whitespace is not allowed: #{raw.inspect}"]
      end

      bracketed_ip = name.start_with?("[") && name.end_with?("]") && ip_address?(name[1..-2])
      if ip_address?(name) || bracketed_ip
        return [nil, "IP addresses are not allowed: #{raw.inspect}"]
      end

      if name.include?(":")
        return [nil, "ports are not allowed: #{raw.inspect}"]
      end

      if name.empty?
        return [nil, "hostname must not be empty"]
      end

      if name.length > MAX_TOTAL_LENGTH
        return [nil, "hostname is too long (max #{MAX_TOTAL_LENGTH} characters): #{raw.inspect}"]
      end

      labels = name.split(".", -1)
      labels.each do |label|
        if label.empty?
          return [nil, "hostname contains an empty label: #{raw.inspect}"]
        end

        if label.length > MAX_LABEL_LENGTH
          return [nil, "hostname label is too long (max #{MAX_LABEL_LENGTH} characters): #{raw.inspect}"]
        end

        unless label.match?(/\A[A-Za-z0-9_-]+\z/)
          return [nil, "hostname contains invalid characters (allowed: letters, digits, hyphen, underscore): #{raw.inspect}"]
        end

        if label.start_with?("-") || label.end_with?("-")
          return [nil, "hostname label must not start or end with a hyphen: #{raw.inspect}"]
        end
      end

      [name, nil]
    end

    def ip_address?(name)
      return false if name.empty?

      begin
        ip = IPAddr.new(name)
        ip.ipv4? || ip.ipv6?
      rescue IPAddr::InvalidAddressError, ArgumentError
        false
      end
    end
  end
end

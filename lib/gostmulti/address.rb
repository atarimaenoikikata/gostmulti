# frozen_string_literal: true

require "ipaddr"

module Gostmulti
  # Validation for host:port addresses used by listen and upstreams.
  module Address
    module_function

    # Returns an error message string, or nil when valid.
    def error_for(value, field)
      unless value.is_a?(String) && !value.empty?
        return "#{field} must be a non-empty string"
      end

      if value.start_with?("[")
        match = /\A\[([^\]]+)\]:([0-9]+)\z/.match(value)
        unless match
          return "#{field} must be a valid host:port address"
        end

        host = match[1]
        port = match[2]
        begin
          ip = IPAddr.new(host)
          unless ip.ipv6?
            return "#{field} must use a valid IPv6 host"
          end
        rescue IPAddr::InvalidAddressError, ArgumentError
          return "#{field} must use a valid IPv6 host"
        end
      else
        if value.count(":") != 1
          return "#{field} must be a valid host:port address"
        end

        host, port = value.split(":", 2)
        unless host.empty?
          host_error = host_error_for(host)
          return "#{field} has an invalid host" if host_error
        end
      end

      unless port.match?(/\A[0-9]+\z/) && (1..65_535).cover?(port.to_i)
        return "#{field} port must be between 1 and 65535"
      end

      nil
    end

    def host_error_for(host)
      return "invalid host" if host.length > 253
      return "invalid host" if host.include?("/") || host.match?(/\s/) || host.include?("@")

      if host.match?(/\A[0-9.]+\z/)
        begin
          ip = IPAddr.new(host)
          return nil if ip.ipv4?
        rescue IPAddr::InvalidAddressError, ArgumentError
          # fall through to invalid
        end
        return "invalid host"
      end

      labels = host.split(".", -1)
      return "invalid host" if labels.empty?

      labels.each do |label|
        return "invalid host" if label.empty? || label.length > 63
        return "invalid host" unless label.match?(/\A[A-Za-z0-9_-]+\z/)
        return "invalid host" if label.start_with?("-") || label.end_with?("-")
      end

      nil
    end
  end
end

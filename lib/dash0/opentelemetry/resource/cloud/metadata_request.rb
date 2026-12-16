# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'uri'

module Dash0
  module OpenTelemetry
    module Resource
      module Cloud
        # Sends single requests to a cloud metadata endpoint over HTTP, without
        # retries or proxies.
        module MetadataRequest
          # Raised when a call fails or the deadline passes.
          class Error < StandardError; end

          module_function

          # Sends one request and returns the response body.
          #
          # @param deadline [Float] the monotonic clock time by which the call
          #   must finish
          # @param required_response_headers [Hash{String => String}] headers the
          #   response must carry with exactly these values
          # @raise [StandardError] on a non-2xx status, a missing required header,
          #   a network error, or when the deadline passes
          def call(method, url, headers, deadline, required_response_headers: {})
            remaining = deadline - now
            raise Error, "deadline passed before #{url}" if remaining <= 0

            # Loaded here so that off the cloud the application does not load it for us.
            require 'net/http'
            uri = URI(url)
            http = Net::HTTP.new(uri.hostname, uri.port, nil)
            http.use_ssl = uri.scheme == 'https'
            http.open_timeout = remaining
            http.read_timeout = remaining
            http.write_timeout = remaining
            http.max_retries = 0
            request = (method == :put ? Net::HTTP::Put : Net::HTTP::Get).new(uri, headers)
            response = http.start { |connection| connection.request(request) }
            raise Error, "#{url} returned #{response.code}" unless response.is_a?(Net::HTTPSuccess)

            required_response_headers.each do |name, value|
              raise Error, "#{url} answered without #{name}: #{value}" unless response[name] == value
            end
            response.body.to_s
          end

          # Returns the monotonic clock time in seconds.
          def now
            Process.clock_gettime(Process::CLOCK_MONOTONIC)
          end
        end
      end
    end
  end
end

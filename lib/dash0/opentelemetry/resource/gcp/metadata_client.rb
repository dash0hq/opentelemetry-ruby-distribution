# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'dash0/opentelemetry/resource/cloud/metadata_request'

module Dash0
  module OpenTelemetry
    module Resource
      module Gcp
        # Calls the GCP metadata server over HTTP: one GET per path, all at once,
        # without retries. Ignores a response that lacks the
        # `Metadata-Flavor: Google` header.
        class MetadataClient
          # Upper bound in seconds for all calls of one lookup together. Detection
          # runs on the startup path, so this is what a hanging server costs at
          # startup.
          DEFAULT_TIMEOUT = 1

          FLAVOR_HEADER = { 'Metadata-Flavor' => 'Google' }.freeze

          def initialize(timeout: DEFAULT_TIMEOUT)
            @timeout = timeout
          end

          # Fetches the given paths, relative to /computeMetadata/v1/, within one
          # deadline.
          #
          # @param base_url [String] the metadata server's base URL
          # @param paths [Array<String>]
          # @return [Hash{String => String}] the body of each path that answered
          #   before the deadline
          def get(base_url, paths)
            # Loaded before the threads start, so a thread killed at the deadline
            # can't leave it half loaded.
            require 'net/http'
            deadline = Cloud::MetadataRequest.now + @timeout
            threads = paths.to_h do |path|
              [path, Thread.new { fetch("#{base_url}/computeMetadata/v1/#{path}", deadline) }]
            end
            threads.each_with_object({}) do |(path, thread), answered|
              remaining = deadline - Cloud::MetadataRequest.now
              body = thread.join([remaining, 0].max)&.value
              answered[path] = body unless body.nil?
            end
          ensure
            threads&.each_value(&:kill)
          end

          private

          def fetch(url, deadline)
            Thread.current.report_on_exception = false
            Cloud::MetadataRequest.call(:get, url, FLAVOR_HEADER, deadline, required_response_headers: FLAVOR_HEADER)
          rescue StandardError
            nil
          end
        end
      end
    end
  end
end

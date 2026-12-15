# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'json'
require 'timeout'
require 'uri'

module Dash0
  module OpenTelemetry
    module Resource
      module Aws
        # Calls the ECS task metadata endpoint v4 and IMDSv2 over HTTP, without
        # retries or proxies. One deadline covers all calls of one lookup.
        class MetadataClient
          # Upper bound in seconds for all calls of one ECS or IMDS lookup together.
          # Detection runs on the startup path, so this is what a hanging endpoint
          # costs at startup.
          DEFAULT_TIMEOUT = 1

          TOKEN_TTL = '60'
          IDENTITY_DOCUMENT_PATH = '/latest/dynamic/instance-identity/document'
          HOSTNAME_PATH = '/latest/meta-data/hostname'
          PARTITION_PATH = '/latest/meta-data/services/partition'

          # Raised when a call fails or the deadline passes.
          class Error < StandardError; end

          def initialize(timeout: DEFAULT_TIMEOUT)
            @timeout = timeout
          end

          # Fetches the container document (the URI itself) and the task document
          # (`<uri>/task`).
          #
          # @param uri [String] the value of ECS_CONTAINER_METADATA_URI_V4
          # @return [Hash{Symbol => Object}, nil] `container:` and `task:`, or nil
          #   if either call failed
          def ecs_metadata(uri)
            within_deadline do |deadline|
              container = JSON.parse(request(:get, uri, {}, deadline))
              task = JSON.parse(request(:get, "#{uri}/task", {}, deadline))
              { container: container, task: task }
            end
          rescue StandardError
            nil
          end

          # Fetches the requested documents from IMDSv2, with one token call.
          #
          # @param endpoint [String] the IMDS base URL
          # @return [Hash{Symbol => Object}] `identity_document:`, `hostname:` and
          #   `partition:`, each present only if requested and fetched before a
          #   call failed
          def imds(endpoint, identity_document:, hostname:, partition:)
            result = {}
            within_deadline do |deadline|
              token = request(:put, "#{endpoint}/latest/api/token",
                              { 'X-aws-ec2-metadata-token-ttl-seconds' => TOKEN_TTL }, deadline)
              get = ->(path) { request(:get, "#{endpoint}#{path}", { 'X-aws-ec2-metadata-token' => token }, deadline) }
              result[:identity_document] = JSON.parse(get.call(IDENTITY_DOCUMENT_PATH)) if identity_document
              result[:hostname] = get.call(HOSTNAME_PATH) if hostname
              result[:partition] = get.call(PARTITION_PATH) if partition
            end
            result
          rescue StandardError
            result
          end

          private

          # Yields the deadline, and stops the block when it passes. The per-call
          # timeouts bound each socket wait; this bounds their sum.
          def within_deadline(&)
            Timeout.timeout(@timeout) { yield(now + @timeout) }
          end

          # Sends one request and returns the response body.
          #
          # @raise [StandardError] on a non-2xx status, a network error, or when
          #   the deadline passes
          def request(method, url, headers, deadline)
            remaining = deadline - now
            raise Error, "deadline passed before #{url}" if remaining <= 0

            # Loaded here so that off AWS the application does not load it for us.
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

            response.body.to_s
          end

          def now
            Process.clock_gettime(Process::CLOCK_MONOTONIC)
          end
        end
      end
    end
  end
end

# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'json'
require 'timeout'
require 'dash0/opentelemetry/resource/cloud/metadata_request'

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

          def request(...)
            Cloud::MetadataRequest.call(...)
          end

          def now = Cloud::MetadataRequest.now
        end
      end
    end
  end
end

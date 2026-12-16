# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'
require 'dash0/opentelemetry/resource/gcp/metadata_client'
require_relative '../../../../collector/fake_metadata_server'

module Dash0
  module OpenTelemetry
    module Resource
      module Gcp
        class MetadataClientTest < Minitest::Test
          def test_returns_each_path_that_answered
            answered = with_server('responses' => { 'project/project-id' => 'example-project' },
                                   'errors' => { 'instance/region' => 503 }) do |url|
              MetadataClient.new(timeout: 0.5).get(url, %w[project/project-id instance/region instance/id])
            end

            assert_equal({ 'project/project-id' => 'example-project' }, answered)
          end

          def test_rejects_responses_without_the_flavor_header
            answered = with_server('responses' => { 'project/project-id' => 'example-project' },
                                   'flavor' => false) do |url|
              MetadataClient.new(timeout: 0.5).get(url, %w[project/project-id])
            end

            assert_empty answered
          end

          def test_one_deadline_covers_all_paths
            started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            answered = with_server('timeout' => true) do |url|
              MetadataClient.new(timeout: 0.2).get(url, %w[a b c d e])
            end

            assert_empty answered
            assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 0.5
          end

          def test_requests_every_path_once
            requests = nil
            with_server('responses' => {}) do |url, server|
              MetadataClient.new(timeout: 0.5).get(url, %w[project/project-id instance/id])
              requests = server.requests
            end

            assert_equal ['GET /computeMetadata/v1/instance/id', 'GET /computeMetadata/v1/project/project-id'],
                         requests.sort
          end

          def test_an_unreachable_server_answers_nothing
            assert_empty MetadataClient.new(timeout: 0.2).get('http://127.0.0.1:1', %w[project/project-id])
          end

          private

          def with_server(behavior)
            server = FakeMetadataServer.new(gcp: behavior)
            yield server.start, server
          ensure
            server&.stop
          end
        end
      end
    end
  end
end

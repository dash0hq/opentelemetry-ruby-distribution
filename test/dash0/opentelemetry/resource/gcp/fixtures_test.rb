# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'
require 'json'
require 'dash0/opentelemetry/resource/gcp/detection'
require 'dash0/opentelemetry/resource/gcp/metadata_client'
require_relative '../../../../collector/fake_metadata_server'

module Dash0
  module OpenTelemetry
    module Resource
      module Gcp
        # Runs every scenario in test/fixtures/gcp against the detection function.
        class FixturesTest < Minitest::Test
          FIXTURES_DIRECTORY = File.expand_path('../../../../fixtures/gcp', __dir__)
          TEST_TIMEOUT = 0.2

          # The opt-out variable is read where the distribution adds the detector,
          # not by the detection function.
          SKIPPED_AT_FUNCTION_LEVEL = %w[opt-out].freeze

          SCENARIOS = Dir.children(FIXTURES_DIRECTORY)
                         .select { |name| File.directory?(File.join(FIXTURES_DIRECTORY, name)) }
                         .sort
                         .freeze

          def test_finds_the_fixtures
            assert_includes SCENARIOS, 'gce-debian12-x86'
          end

          (SCENARIOS - SKIPPED_AT_FUNCTION_LEVEL).each do |scenario|
            define_method("test_#{scenario.tr('-', '_')}") { run_scenario(scenario) }
          end

          private

          def run_scenario(scenario)
            directory = File.join(FIXTURES_DIRECTORY, scenario)
            metadata_file = File.join(directory, 'metadata.json')
            metadata = File.exist?(metadata_file) ? read_json(metadata_file) : nil

            server = FakeMetadataServer.new(gcp: metadata || {})
            base_url = server.start
            begin
              env = read_json(File.join(directory, 'env.json'))
              env['GCE_METADATA_HOST'] = base_url.delete_prefix('http://')

              started = Cloud::MetadataRequest.now
              attributes = Detection.detect(
                root: File.join(directory, 'root'),
                env: env,
                metadata: MetadataClient.new(timeout: TEST_TIMEOUT)
              )

              assert_equal read_json(File.join(directory, 'expected.json')), attributes
              assert_operator Cloud::MetadataRequest.now - started, :<, TEST_TIMEOUT + 0.5
              if metadata.nil?
                assert_empty server.requests
              else
                assert_empty server.requests.grep(/\?/)
                assert_empty server.requests.grep(/numeric-project-id/)
              end
            ensure
              server.stop
            end
          end

          def read_json(file)
            JSON.parse(File.read(file))
          end
        end
      end
    end
  end
end

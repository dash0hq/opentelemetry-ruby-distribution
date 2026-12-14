# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'
require 'json'
require 'uri'
require 'dash0/opentelemetry/resource/aws/detection'
require 'dash0/opentelemetry/resource/aws/metadata_client'
require_relative '../../../../collector/fake_metadata_server'

module Dash0
  module OpenTelemetry
    module Resource
      module Aws
        # Runs every scenario in test/fixtures/aws against the detection function.
        class FixturesTest < Minitest::Test
          FIXTURES_DIRECTORY = File.expand_path('../../../../fixtures/aws', __dir__)
          TEST_TIMEOUT = 0.2

          # The opt-out variable is read where the distribution adds the detector,
          # not by the detection function.
          SKIPPED_AT_FUNCTION_LEVEL = %w[opt-out].freeze

          SCENARIOS = Dir.children(FIXTURES_DIRECTORY)
                         .select { |name| File.directory?(File.join(FIXTURES_DIRECTORY, name)) }
                         .sort
                         .freeze

          def test_finds_the_fixtures
            assert_includes SCENARIOS, 'ec2-nitro-al2023-x86'
          end

          (SCENARIOS - SKIPPED_AT_FUNCTION_LEVEL).each do |scenario|
            define_method("test_#{scenario.tr('-', '_')}") { run_scenario(scenario) }
          end

          private

          def run_scenario(scenario)
            directory = File.join(FIXTURES_DIRECTORY, scenario)
            ecs = read_ecs_fixture(File.join(directory, 'ecs-metadata-v4'))
            imds_file = File.join(directory, 'imds.json')
            imds = File.exist?(imds_file) ? read_json(imds_file) : nil

            server = FakeMetadataServer.new(ecs: ecs, imds: imds)
            base_url = server.start
            begin
              env = read_json(File.join(directory, 'env.json'))
              if env['ECS_CONTAINER_METADATA_URI_V4']
                env['ECS_CONTAINER_METADATA_URI_V4'] = base_url + URI(env['ECS_CONTAINER_METADATA_URI_V4']).path
              end
              env['AWS_EC2_METADATA_SERVICE_ENDPOINT'] = base_url

              attributes = Detection.detect(
                root: File.join(directory, 'root'),
                env: env,
                metadata: MetadataClient.new(timeout: TEST_TIMEOUT)
              )

              assert_equal read_json(File.join(directory, 'expected.json')), attributes
              assert_empty(server.requests.grep(%r{ /v4/})) unless ecs
              assert_empty(server.requests.grep(%r{ /latest/})) unless imds
            ensure
              server.stop
            end
          end

          def read_ecs_fixture(directory)
            return nil unless File.directory?(directory)

            behavior_file = File.join(directory, 'behavior.json')
            return read_json(behavior_file).transform_keys(&:to_sym) if File.exist?(behavior_file)

            {
              behavior: 'answers',
              container: File.read(File.join(directory, 'container.json')),
              task: File.read(File.join(directory, 'task.json'))
            }
          end

          def read_json(file)
            JSON.parse(File.read(file))
          end
        end
      end
    end
  end
end

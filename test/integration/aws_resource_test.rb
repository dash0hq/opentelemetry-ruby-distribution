# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'
require 'json'
require 'uri'
require_relative 'integration_helper'
require_relative '../collector/fake_metadata_server'

module Dash0
  module OpenTelemetry
    class AwsResourceTest < Minitest::Test
      include IntegrationHelper

      SCENARIO = File.join(REPO_ROOT, 'test', 'fixtures', 'aws', 'ecs-fargate-service-task')

      def test_detects_ecs_by_default
        attributes = resource_on_ecs({})

        assert_equal 'aws_ecs', attributes['cloud.platform']
        assert_equal 'us-west-2', attributes['cloud.region']
        assert_equal expected['aws.ecs.task.arn'], attributes['aws.ecs.task.arn']
        assert_equal expected['container.id'], attributes['container.id']
        assert_equal 'dash0-ruby', attributes['telemetry.distro.name']
      end

      def test_otel_resource_attributes_win
        attributes = resource_on_ecs('OTEL_RESOURCE_ATTRIBUTES' => 'cloud.region=from-env,aws.ecs.task.family=mine')

        assert_equal 'from-env', attributes['cloud.region']
        assert_equal 'mine', attributes['aws.ecs.task.family']
        assert_equal 'aws_ecs', attributes['cloud.platform']
      end

      def test_opt_out_adds_nothing_and_calls_nothing
        requests = []
        attributes = resource_on_ecs({ 'DASH0_AWS_RESOURCE_DETECTION' => 'false' }, requests)

        assert_empty attributes.keys.grep(/\A(cloud|aws)\./)
        assert_empty requests
      end

      private

      def expected
        @expected ||= JSON.parse(File.read(File.join(SCENARIO, 'expected.json')))
      end

      # Boots the telemetry app against the scenario's fake ECS endpoint and
      # returns the exported resource attributes.
      def resource_on_ecs(env, requests = [])
        metadata = File.join(SCENARIO, 'ecs-metadata-v4')
        server = FakeMetadataServer.new(
          ecs: {
            behavior: 'answers',
            container: File.read(File.join(metadata, 'container.json')),
            task: File.read(File.join(metadata, 'task.json'))
          },
          imds: nil
        )
        base_url = server.start
        scenario_env = JSON.parse(File.read(File.join(SCENARIO, 'env.json')))
        uri = base_url + URI(scenario_env['ECS_CONTAINER_METADATA_URI_V4']).path
        with_collector do |collector|
          _stdout, stderr, status = run_distro_app(
            'telemetry_app.rb',
            env: {
              'DASH0_OTEL_COLLECTOR_BASE_URL' => collector.base_url,
              'ECS_CONTAINER_METADATA_URI_V4' => uri,
              'KUBERNETES_SERVICE_HOST' => nil,
              'AWS_LAMBDA_FUNCTION_NAME' => nil
            }.merge(env)
          )

          assert_predicate status, :success?, "app exited non-zero:\n#{stderr}"
          wait_until { collector.span_names.include?('work') }
          requests.concat(server.requests)
          collector.resource_attributes
        end
      ensure
        server&.stop
      end
    end
  end
end

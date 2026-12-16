# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'
require 'json'
require_relative 'integration_helper'
require_relative '../collector/fake_metadata_server'

module Dash0
  module OpenTelemetry
    class GcpResourceTest < Minitest::Test
      include IntegrationHelper

      SCENARIO = File.join(REPO_ROOT, 'test', 'fixtures', 'gcp', 'cloud-run-service-gen1')

      def test_detects_cloud_run_by_default
        attributes = resource_on_cloud_run({})

        expected.each { |key, value| assert_equal value, attributes[key], key }
        assert_equal 'dash0-ruby', attributes['telemetry.distro.name']
      end

      def test_otel_resource_attributes_win
        attributes = resource_on_cloud_run('OTEL_RESOURCE_ATTRIBUTES' => 'cloud.region=from-env,faas.name=mine')

        assert_equal 'from-env', attributes['cloud.region']
        assert_equal 'mine', attributes['faas.name']
        assert_equal 'gcp_cloud_run', attributes['cloud.platform']
      end

      def test_opt_out_adds_nothing_and_calls_nothing
        requests = []
        attributes = resource_on_cloud_run({ 'DASH0_GCP_RESOURCE_DETECTION' => 'false' }, requests)

        assert_empty attributes.keys.grep(/\A(cloud|faas|gcp)\./)
        assert_empty requests
      end

      private

      def expected
        @expected ||= JSON.parse(File.read(File.join(SCENARIO, 'expected.json')))
      end

      # Boots the telemetry app as a Cloud Run service against the scenario's
      # fake metadata server and returns the exported resource attributes.
      def resource_on_cloud_run(env, requests = [])
        server = FakeMetadataServer.new(gcp: JSON.parse(File.read(File.join(SCENARIO, 'metadata.json'))))
        base_url = server.start
        scenario_env = JSON.parse(File.read(File.join(SCENARIO, 'env.json')))
        with_collector do |collector|
          _stdout, stderr, status = run_distro_app(
            'telemetry_app.rb',
            env: scenario_env.merge(
              'DASH0_OTEL_COLLECTOR_BASE_URL' => collector.base_url,
              'GCE_METADATA_HOST' => base_url.delete_prefix('http://'),
              'KUBERNETES_SERVICE_HOST' => nil
            ).merge(env)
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

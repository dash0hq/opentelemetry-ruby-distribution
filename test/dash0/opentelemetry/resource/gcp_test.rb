# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'
require 'json'
require 'dash0/opentelemetry'

module Dash0
  module OpenTelemetry
    module Resource
      class GcpTest < Minitest::Test
        include TestHelpers

        FIXTURES_DIRECTORY = File.expand_path('../../../fixtures/gcp', __dir__)

        # Answers no metadata call.
        class NoMetadata
          def get(*) = {}
        end

        def test_opt_out_fixture_adds_nothing
          attributes = detect_scenario('opt-out')

          assert_empty attributes
        end

        def test_the_opt_out_fixture_host_is_detected_without_the_variable
          attributes = detect_scenario('opt-out', { 'DASH0_GCP_RESOURCE_DETECTION' => nil })

          assert_equal 'gcp_compute_engine', attributes['cloud.platform']
        end

        def test_opt_out_ignores_case
          attributes = detect_scenario('opt-out', { 'DASH0_GCP_RESOURCE_DETECTION' => 'FALSE' })

          assert_empty attributes
        end

        def test_other_values_leave_it_on
          attributes = detect_scenario('opt-out', { 'DASH0_GCP_RESOURCE_DETECTION' => 'off' })

          assert_equal 'gcp_compute_engine', attributes['cloud.platform']
        end

        def test_except_leaves_out_the_given_keys
          attributes = detect_scenario('cloud-run-job', {}, except: %w[faas.name])

          refute attributes.key?('faas.name')
          assert_equal 'gcp_cloud_run', attributes['cloud.platform']
        end

        private

        # Runs the detector against a fixture's root and environment in a clean
        # process, and returns the detected attributes.
        def detect_scenario(scenario, env_overrides = {}, except: [])
          directory = File.join(FIXTURES_DIRECTORY, scenario)
          env = JSON.parse(File.read(File.join(directory, 'env.json'))).merge(env_overrides)
          result = run_in_subprocess do
            %w[KUBERNETES_SERVICE_HOST DASH0_GCP_RESOURCE_DETECTION].each { |key| ENV.delete(key) }
            env.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
            require 'opentelemetry-sdk'
            Gcp.detect(except: except, root: File.join(directory, 'root'), metadata: NoMetadata.new)
               .attribute_enumerator.to_h
          end
          result.is_a?(Hash) && result[:error] ? flunk(result[:error]) : result
        end
      end
    end
  end
end

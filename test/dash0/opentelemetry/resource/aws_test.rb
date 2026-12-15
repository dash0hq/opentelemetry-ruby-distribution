# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'
require 'json'
require 'dash0/opentelemetry'

module Dash0
  module OpenTelemetry
    module Resource
      class AwsTest < Minitest::Test
        include TestHelpers

        FIXTURES_DIRECTORY = File.expand_path('../../../fixtures/aws', __dir__)

        # Answers no metadata call.
        class NoMetadata
          def ecs_metadata(*) = nil
          def imds(*, **) = {}
        end

        def test_opt_out_fixture_adds_nothing
          attributes = detect_scenario('opt-out')

          assert_empty attributes
        end

        def test_the_opt_out_fixture_host_is_detected_without_the_variable
          attributes = detect_scenario('opt-out', { 'DASH0_AWS_RESOURCE_DETECTION' => nil })

          assert_equal 'aws_ec2', attributes['cloud.platform']
        end

        def test_opt_out_ignores_case
          attributes = detect_scenario('opt-out', { 'DASH0_AWS_RESOURCE_DETECTION' => 'False' })

          assert_empty attributes
        end

        def test_other_values_leave_it_on
          attributes = detect_scenario('opt-out', { 'DASH0_AWS_RESOURCE_DETECTION' => 'no' })

          assert_equal 'aws_ec2', attributes['cloud.platform']
        end

        def test_except_leaves_out_the_given_keys
          attributes = detect_scenario('ec2-nitro-al2023-x86', {}, except: %w[host.name cloud.region])

          refute attributes.key?('host.name')
          refute attributes.key?('cloud.region')
          assert_equal 'aws_ec2', attributes['cloud.platform']
        end

        def test_resource_attribute_keys_from_env_parses_as_the_sdk_does
          keys = with_env('OTEL_RESOURCE_ATTRIBUTES' => 'host.name=a, cloud.region=b,empty=,novalue,=x') do
            Aws.resource_attribute_keys_from_env
          end

          assert_equal ['host.name', ' cloud.region', ''], keys
        end

        def test_resource_attribute_keys_from_env_without_the_variable
          with_env('OTEL_RESOURCE_ATTRIBUTES' => nil) do
            assert_empty Aws.resource_attribute_keys_from_env
          end
        end

        private

        # Runs the detector against a fixture's root and environment in a clean
        # process, and returns the detected attributes.
        def detect_scenario(scenario, env_overrides = {}, except: [])
          directory = File.join(FIXTURES_DIRECTORY, scenario)
          env = JSON.parse(File.read(File.join(directory, 'env.json'))).merge(env_overrides)
          result = run_in_subprocess do
            env.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
            require 'opentelemetry-sdk'
            Aws.detect(except: except, root: File.join(directory, 'root'), metadata: NoMetadata.new)
               .attribute_enumerator.to_h
          end
          result.is_a?(Hash) && result[:error] ? flunk(result[:error]) : result
        end
      end
    end
  end
end

# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'
require 'json'
require 'stringio'
require 'uri'
require 'dash0/opentelemetry'
require_relative '../../../collector/fake_metadata_server'

module Dash0
  module OpenTelemetry
    module DeclarativeConfig
      class ResourceDetectorsTest < Minitest::Test
        include TestHelpers

        ECS_SCENARIO = File.expand_path('../../../fixtures/aws/ecs-fargate-service-task', __dir__)

        TRACER_PROVIDER_YAML = <<~YAML
          tracer_provider:
            processors:
              - simple:
                  exporter:
                    console: {}
        YAML

        def test_dash0_distribution_detector_adds_distro_attributes
          attributes = boot_resource(<<~YAML)
            resource:
              detection/development:
                detectors:
                  - dash0_distribution: {}
                  - dash0_kubernetes: {}
          YAML

          assert_equal 'dash0-ruby', attributes['telemetry.distro.name']
          assert_equal Dash0::OpenTelemetry::VERSION, attributes['telemetry.distro.version']
        end

        def test_dash0_detectors_apply_only_when_named
          attributes = boot_resource('resource: {}')

          assert_nil attributes['telemetry.distro.name']
        end

        def test_service_name_fallback_replaces_the_default_service_name
          attributes = boot_resource(<<~YAML, 'OTEL_SERVICE_NAME' => nil)
            resource:
              attributes:
                - name: service.name
                  value: ${OTEL_SERVICE_NAME:-unknown_service}
              detection/development:
                detectors:
                  - dash0_service_name: {}
          YAML

          assert_equal 'my_worker', attributes['service.name']
        end

        def test_service_name_fallback_keeps_a_service_name_set_by_the_file
          attributes = boot_resource(<<~YAML)
            resource:
              attributes:
                - name: service.name
                  value: from-file
              detection/development:
                detectors:
                  - dash0_service_name: {}
          YAML

          assert_equal 'from-file', attributes['service.name']
        end

        def test_service_name_fallback_uses_otel_service_name
          attributes = boot_resource(<<~YAML, 'OTEL_SERVICE_NAME' => 'from-env')
            resource:
              detection/development:
                detectors:
                  - dash0_service_name: {}
          YAML

          assert_equal 'from-env', attributes['service.name']
        end

        def test_service_name_fallback_applies_only_when_named
          attributes = boot_resource('resource: {}', 'OTEL_SERVICE_NAME' => nil)

          assert_equal 'unknown_service', attributes['service.name']
        end

        OPT_OUT_ENV = 'DASH0_AWS_RESOURCE_DETECTION'
        GCP_OPT_OUT_ENV = 'DASH0_GCP_RESOURCE_DETECTION'
        GCP_SCENARIO = File.expand_path('../../../fixtures/gcp/cloud-run-service-gen2', __dir__)
        CLOUD_ENV = {
          OPT_OUT_ENV => nil, GCP_OPT_OUT_ENV => nil,
          'FUNCTION_TARGET' => nil, 'GAE_SERVICE' => nil, 'CLOUD_RUN_WORKER_POOL' => nil,
          'CLOUD_RUN_INSTANCE' => nil
        }.freeze

        def test_with_cloud_detectors_appends_them_once_and_replaces_upstream_aws
          names, stderr = capture_log(CLOUD_ENV) do
            ResourceDetectors.with_cloud_detectors(%w[container aws dash0_aws dash0_kubernetes])
          end

          assert_equal ['container', ResourceDetectors::UPSTREAM_AWS_KEPT_ENTRY, 'dash0_kubernetes', 'dash0_aws',
                        'dash0_gcp'], names
          assert_equal 1, stderr.lines.count
          assert_includes stderr, 'names the upstream aws resource detector; using dash0_aws'
        end

        def test_with_cloud_detectors_adds_them_to_an_empty_list
          names, stderr = capture_log(CLOUD_ENV) { ResourceDetectors.with_cloud_detectors([]) }

          assert_equal %w[dash0_aws dash0_gcp], names
          assert_empty stderr
        end

        def test_with_cloud_detectors_turned_off_drops_dash0_aws_and_keeps_upstream_aws
          names, stderr = capture_log(CLOUD_ENV.merge(OPT_OUT_ENV => 'false')) do
            ResourceDetectors.with_cloud_detectors(%w[aws dash0_aws container])
          end

          assert_equal %w[aws container dash0_gcp], names
          assert_equal 1, stderr.lines.count
          assert_includes stderr, 'names dash0_aws, but DASH0_AWS_RESOURCE_DETECTION=false turns it off'
        end

        def test_with_cloud_detectors_replaces_upstream_google_cloud_platform
          names, stderr = capture_log(CLOUD_ENV) do
            ResourceDetectors.with_cloud_detectors(%w[google_cloud_platform dash0_gcp container])
          end

          assert_equal %w[container dash0_aws dash0_gcp], names
          assert_equal 1, stderr.lines.count
          assert_includes stderr, 'names the upstream google_cloud_platform resource detector; using dash0_gcp ' \
                                  'in place of it. Set DASH0_GCP_RESOURCE_DETECTION=false to keep it.'
        end

        def test_with_cloud_detectors_keeps_google_cloud_platform_on_out_of_scope_platforms
          [{ 'GAE_SERVICE' => 'default' }, { 'CLOUD_RUN_WORKER_POOL' => 'pool' },
           { 'CLOUD_RUN_INSTANCE' => 'instance' }, { 'FUNCTION_TARGET' => 'handler' }].each do |platform_env|
            names, stderr = capture_log(CLOUD_ENV.merge(platform_env)) do
              ResourceDetectors.with_cloud_detectors(%w[google_cloud_platform])
            end

            assert_equal %w[google_cloud_platform dash0_aws dash0_gcp], names, platform_env
            assert_empty stderr
          end
        end

        def test_with_cloud_detectors_replaces_google_cloud_platform_for_a_cloud_run_function
          names, = capture_log(CLOUD_ENV.merge('FUNCTION_TARGET' => 'handler', 'K_CONFIGURATION' => 'fn')) do
            ResourceDetectors.with_cloud_detectors(%w[google_cloud_platform])
          end

          assert_equal %w[dash0_aws dash0_gcp], names
        end

        def test_with_cloud_detectors_turned_off_drops_dash0_gcp_and_keeps_upstream_gcp
          names, stderr = capture_log(CLOUD_ENV.merge(GCP_OPT_OUT_ENV => 'false')) do
            ResourceDetectors.with_cloud_detectors(%w[dash0_gcp google_cloud_platform])
          end

          assert_equal %w[google_cloud_platform dash0_aws], names
          assert_equal 1, stderr.lines.count
          assert_includes stderr, 'names dash0_gcp, but DASH0_GCP_RESOURCE_DETECTION=false turns it off'
        end

        def test_dash0_gcp_runs_without_being_named
          result = boot_on_cloud_run(<<~YAML)
            resource:
              detection/development:
                detectors:
                  - container: {}
          YAML

          assert_equal gcp_expected, result[:attributes].slice(*gcp_expected.keys)
        end

        def test_dash0_gcp_runs_without_a_detection_section
          result = boot_on_cloud_run('resource: {}')

          assert_equal 'gcp_cloud_run', result[:attributes]['cloud.platform']
        end

        def test_dash0_gcp_runs_without_a_resource_section
          result = boot_on_cloud_run('')

          assert_equal 'gcp_cloud_run', result[:attributes]['cloud.platform']
          assert_equal 'unknown_service', result[:attributes]['service.name']
        end

        def test_attributes_set_in_the_file_win_over_dash0_gcp
          result = boot_on_cloud_run(<<~YAML)
            resource:
              attributes:
                - name: cloud.region
                  value: from-file
              attributes_list: faas.name=from-list
          YAML

          assert_equal 'from-file', result[:attributes]['cloud.region']
          assert_equal 'from-list', result[:attributes]['faas.name']
          assert_equal 'gcp_cloud_run', result[:attributes]['cloud.platform']
        end

        def test_upstream_google_cloud_platform_in_the_file_runs_as_dash0_gcp
          result = boot_on_cloud_run(<<~YAML)
            resource:
              detection/development:
                detectors:
                  - google_cloud_platform: {}
          YAML

          assert_equal 'gcp_cloud_run', result[:attributes]['cloud.platform']
          assert_equal 1, result[:stderr].scan('names the upstream google_cloud_platform resource detector').count
          refute_includes result[:stderr], 'is not available'
        end

        def test_gcp_opt_out_wins_over_a_file_that_names_dash0_gcp
          result = boot_on_cloud_run(<<~YAML, GCP_OPT_OUT_ENV => 'false')
            resource:
              detection/development:
                detectors:
                  - dash0_gcp: {}
          YAML

          assert_empty result[:attributes].keys.grep(/\A(cloud|faas|gcp)\./)
          assert_empty result[:requests]
          assert_includes result[:stderr], 'names dash0_gcp, but DASH0_GCP_RESOURCE_DETECTION=false turns it off'
          refute_includes result[:stderr], 'unknown resource detector'
        end

        def test_gcp_opt_out_leaves_upstream_google_cloud_platform_as_configured
          result = boot_on_cloud_run(<<~YAML, GCP_OPT_OUT_ENV => 'false')
            resource:
              detection/development:
                detectors:
                  - google_cloud_platform: {}
          YAML

          assert_empty result[:attributes].keys.grep(/\A(cloud|faas|gcp)\./)
          assert_empty result[:requests]
          refute_includes result[:stderr], 'names the upstream google_cloud_platform resource detector'
        end

        def test_dash0_aws_runs_without_being_named
          result = boot_on_ecs(<<~YAML)
            resource:
              detection/development:
                detectors:
                  - container: {}
          YAML

          assert_equal 'aws_ecs', result[:attributes]['cloud.platform']
          assert_equal ecs_expected['aws.ecs.task.arn'], result[:attributes]['aws.ecs.task.arn']
        end

        def test_dash0_aws_runs_without_a_detection_section
          result = boot_on_ecs('resource: {}')

          assert_equal 'aws_ecs', result[:attributes]['cloud.platform']
        end

        def test_dash0_aws_runs_without_a_resource_section
          result = boot_on_ecs('')

          assert_equal 'aws_ecs', result[:attributes]['cloud.platform']
          assert_equal 'unknown_service', result[:attributes]['service.name']
        end

        def test_attributes_set_in_the_file_win_over_dash0_aws
          result = boot_on_ecs(<<~YAML)
            resource:
              attributes:
                - name: cloud.region
                  value: from-file
              attributes_list: aws.ecs.task.family=from-list
          YAML

          assert_equal 'from-file', result[:attributes]['cloud.region']
          assert_equal 'from-list', result[:attributes]['aws.ecs.task.family']
          assert_equal 'aws_ecs', result[:attributes]['cloud.platform']
        end

        def test_detection_filters_apply_to_dash0_aws
          result = boot_on_ecs(<<~YAML)
            resource:
              detection/development:
                attributes:
                  excluded:
                    - aws.log.*
          YAML

          assert_empty result[:attributes].keys.grep(/\Aaws\.log\./)
          assert_equal 'aws_ecs', result[:attributes]['cloud.platform']
        end

        def test_upstream_aws_in_the_file_runs_as_dash0_aws
          result = boot_on_ecs(<<~YAML)
            resource:
              detection/development:
                detectors:
                  - aws: {}
          YAML

          assert_equal 'aws_ecs', result[:attributes]['cloud.platform']
          assert_equal 1, result[:stderr].scan('names the upstream aws resource detector').count
        end

        def test_opt_out_wins_over_a_file_that_names_dash0_aws
          result = boot_on_ecs(<<~YAML, OPT_OUT_ENV => 'false')
            resource:
              detection/development:
                detectors:
                  - dash0_aws: {}
          YAML

          assert_empty result[:attributes].keys.grep(/\A(cloud|aws)\./)
          assert_empty result[:requests]
          assert_includes result[:stderr], 'names dash0_aws, but DASH0_AWS_RESOURCE_DETECTION=false turns it off'
          refute_includes result[:stderr], 'unknown resource detector'
        end

        def test_opt_out_leaves_upstream_aws_as_configured
          result = boot_on_ecs(<<~YAML, OPT_OUT_ENV => 'false')
            resource:
              detection/development:
                detectors:
                  - aws: {}
          YAML

          assert_empty result[:attributes].keys.grep(/\A(cloud|aws)\./)
          refute_includes result[:stderr], 'names the upstream aws resource detector'
        end

        def test_install_skips_an_unsupported_opentelemetry_config
          result = run_in_subprocess do
            require 'stringio'
            require 'dash0/opentelemetry'
            Dash0::OpenTelemetry::SdkConfiguration.require_sdk_gems
            require 'opentelemetry-config'
            ::OpenTelemetry::Config.singleton_class.send(:remove_method, :run_detector)

            $stderr = StringIO.new
            ResourceDetectors.install
            {
              patched: ::OpenTelemetry::Config.singleton_class.ancestors.include?(ResourceDetectors::ConfigPatch),
              stderr: $stderr.string
            }
          end

          refute result[:error], result[:error]
          refute result[:patched]
          assert_includes result[:stderr], 'not supported by the Dash0 resource detectors'
        end

        private

        # Runs the block with the given environment and returns its result and
        # what it logged.
        def capture_log(env, &)
          stderr = StringIO.new
          original = $stderr
          $stderr = stderr
          result = with_env(env, &)
          [result, stderr.string]
        ensure
          $stderr = original
        end

        def gcp_expected
          @gcp_expected ||= JSON.parse(File.read(File.join(GCP_SCENARIO, 'expected.json')))
        end

        def ecs_expected
          @ecs_expected ||= JSON.parse(File.read(File.join(ECS_SCENARIO, 'expected.json')))
        end

        # Boots from a configuration file with the given resource section on a
        # fake ECS task, and returns the resource attributes, what was logged,
        # and the metadata requests made.
        def boot_on_ecs(resource_yaml, env = {})
          metadata = File.join(ECS_SCENARIO, 'ecs-metadata-v4')
          server = FakeMetadataServer.new(
            ecs: {
              behavior: 'answers',
              container: File.read(File.join(metadata, 'container.json')),
              task: File.read(File.join(metadata, 'task.json'))
            },
            imds: nil
          )
          base_url = server.start
          path = write_config_file("file_format: \"1.0\"\n#{resource_yaml}\n#{TRACER_PROVIDER_YAML}")
          scenario_env = JSON.parse(File.read(File.join(ECS_SCENARIO, 'env.json')))
          uri = base_url + URI(scenario_env['ECS_CONTAINER_METADATA_URI_V4']).path
          child_env = {
            'OTEL_CONFIG_FILE' => path,
            'ECS_CONTAINER_METADATA_URI_V4' => uri,
            'KUBERNETES_SERVICE_HOST' => nil,
            'AWS_LAMBDA_FUNCTION_NAME' => nil,
            OPT_OUT_ENV => nil
          }.merge(env)

          result = run_in_subprocess(child_env) do
            $stderr = StringIO.new
            require 'dash0-opentelemetry'
            { attributes: ::OpenTelemetry.tracer_provider.resource.attribute_enumerator.to_h, stderr: $stderr.string }
          end

          refute result[:error], result[:error]
          result.merge(requests: server.requests)
        ensure
          server&.stop
        end

        # Boots from a configuration file with the given resource section as a
        # Cloud Run service against a fake metadata server, and returns the
        # resource attributes, what was logged, and the metadata requests made.
        def boot_on_cloud_run(resource_yaml, env = {})
          server = FakeMetadataServer.new(gcp: JSON.parse(File.read(File.join(GCP_SCENARIO, 'metadata.json'))))
          base_url = server.start
          path = write_config_file("file_format: \"1.0\"\n#{resource_yaml}\n#{TRACER_PROVIDER_YAML}")
          child_env = JSON.parse(File.read(File.join(GCP_SCENARIO, 'env.json'))).merge(
            'OTEL_CONFIG_FILE' => path,
            'GCE_METADATA_HOST' => base_url.delete_prefix('http://'),
            'KUBERNETES_SERVICE_HOST' => nil
          ).merge(CLOUD_ENV).merge(env)

          result = run_in_subprocess(child_env) do
            $stderr = StringIO.new
            require 'dash0-opentelemetry'
            { attributes: ::OpenTelemetry.tracer_provider.resource.attribute_enumerator.to_h, stderr: $stderr.string }
          end

          refute result[:error], result[:error]
          result.merge(requests: server.requests)
        ensure
          server&.stop
        end

        # Boots from a configuration file with the given resource section and
        # returns the tracer provider's resource attributes.
        def boot_resource(resource_yaml, env = {})
          path = write_config_file("file_format: \"1.0\"\n#{resource_yaml}\n#{TRACER_PROVIDER_YAML}")

          result = run_in_subprocess(env.merge('OTEL_CONFIG_FILE' => path)) do
            require 'tmpdir'
            # Give the service name fallback a predictable program name and no project root.
            Dir.chdir(Dir.mktmpdir)
            $PROGRAM_NAME = '/app/my_worker.rb'
            require 'dash0-opentelemetry'
            ::OpenTelemetry.tracer_provider.resource.attribute_enumerator.to_h
          end

          refute result.is_a?(Hash) && result[:error], result.is_a?(Hash) && result[:error]
          result
        end
      end
    end
  end
end

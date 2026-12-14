# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'
require 'fileutils'
require 'json'
require 'tmpdir'
require 'dash0/opentelemetry/resource/aws/detection'

module Dash0
  module OpenTelemetry
    module Resource
      module Aws
        class DetectionTest < Minitest::Test
          # Records calls and answers with the given values.
          class FakeMetadata
            attr_reader :calls

            def initialize(ecs: nil, imds: {}, raise_error: false)
              @ecs = ecs
              @imds = imds
              @raise_error = raise_error
              @calls = []
            end

            def ecs_metadata(uri)
              @calls << [:ecs, uri]
              raise 'boom' if @raise_error

              @ecs
            end

            def imds(endpoint, **request)
              @calls << [:imds, endpoint, request]
              raise 'boom' if @raise_error

              @imds
            end
          end

          IDENTITY_DOCUMENT = {
            'accountId' => '123456789012',
            'region' => 'us-west-2',
            'availabilityZone' => 'us-west-2a',
            'instanceId' => 'i-0123456789abcdef0',
            'instanceType' => 't3.micro',
            'imageId' => 'ami-0123456789abcdef1'
          }.freeze

          TASK = {
            'TaskARN' => 'arn:aws:ecs:us-west-2:123456789012:task/cluster/0123456789abcdef',
            'Cluster' => 'arn:aws:ecs:us-west-2:123456789012:cluster/cluster',
            'LaunchType' => 'FARGATE',
            'Family' => 'family',
            'Revision' => '3'
          }.freeze

          def setup
            @root = Dir.mktmpdir
          end

          def teardown
            FileUtils.rm_rf(@root)
          end

          def test_xen_with_an_amazon_bios_version_is_ec2
            write('/sys/class/dmi/id/sys_vendor', "Xen\n")
            write('/sys/class/dmi/id/bios_version', "4.11.amazon\n")

            assert_equal 'aws_ec2', detect(env: disabled_imds)['cloud.platform']
          end

          def test_xen_with_an_ec2_hypervisor_uuid_in_upper_case_is_ec2
            write('/sys/class/dmi/id/sys_vendor', "Xen\n")
            write('/sys/hypervisor/uuid', "EC2E1916-9099-7CAF-FD21-012345678912\n")

            assert_equal 'aws_ec2', detect(env: disabled_imds)['cloud.platform']
          end

          def test_ec2_hypervisor_uuid_without_the_xen_vendor_is_not_ec2
            write('/sys/class/dmi/id/sys_vendor', "QEMU\n")
            write('/sys/hypervisor/uuid', "ec2e1916-9099-7caf-fd21-012345678912\n")
            metadata = FakeMetadata.new

            assert_empty detect(metadata: metadata)
            assert_empty metadata.calls
          end

          def test_kubernetes_service_host_of_only_whitespace_is_not_kubernetes
            nitro

            refute_empty detect(env: disabled_imds.merge('KUBERNETES_SERVICE_HOST' => ' '))
          end

          def test_lambda_adds_nothing_and_calls_nothing
            nitro
            metadata = FakeMetadata.new

            assert_empty detect(env: { 'AWS_LAMBDA_FUNCTION_NAME' => 'fn' }, metadata: metadata)
            assert_empty metadata.calls
          end

          def test_imds_asks_only_for_what_the_files_lack
            nitro
            write('/run/cloud-init/instance-data.json', JSON.generate(
                                                          'v1' => { 'region' => 'us-west-2',
                                                                    'availability_zone' => 'us-west-2a',
                                                                    'instance_id' => 'i-0123456789abcdef9' },
                                                          'ds' => { 'dynamic' => { 'instance-identity' => {
                                                            'document' => IDENTITY_DOCUMENT
                                                          } } }
                                                        ))
            metadata = FakeMetadata.new(imds: { hostname: 'ip-192-0-2-10', partition: 'aws' })

            attributes = detect(metadata: metadata)

            expected_request = { identity_document: false, hostname: true, partition: true }

            assert_equal [[:imds, 'http://169.254.169.254', expected_request]], metadata.calls
            assert_equal 'ip-192-0-2-10', attributes['host.name']
            assert_equal 'arn:aws:ec2:us-west-2:123456789012:instance/i-0123456789abcdef9',
                         attributes['cloud.resource_id']
          end

          def test_files_win_over_imds
            nitro
            metadata = FakeMetadata.new(imds: {
                                          identity_document: IDENTITY_DOCUMENT.merge('instanceId' => 'i-fromimds',
                                                                                     'instanceType' => 'm5.large'),
                                          partition: 'aws'
                                        })

            attributes = detect(metadata: metadata)

            assert_equal 'i-0123456789abcdef9', attributes['host.id']
            assert_equal 't3.small', attributes['host.type']
            assert_equal 'us-west-2', attributes['cloud.region']
          end

          def test_imds_endpoint_honors_the_variable_without_a_trailing_slash
            nitro
            metadata = FakeMetadata.new

            detect(env: { 'AWS_EC2_METADATA_SERVICE_ENDPOINT' => 'http://[fd00:ec2::254]/' }, metadata: metadata)

            assert_equal 'http://[fd00:ec2::254]', metadata.calls.first[1]
          end

          def test_imds_disabled_ignores_case
            nitro
            metadata = FakeMetadata.new

            detect(env: { 'AWS_EC2_METADATA_DISABLED' => 'TRUE' }, metadata: metadata)

            assert_empty metadata.calls
          end

          def test_resource_id_needs_the_partition
            nitro
            metadata = FakeMetadata.new(imds: { identity_document: IDENTITY_DOCUMENT })

            attributes = detect(metadata: metadata)

            assert_equal '123456789012', attributes['cloud.account.id']
            refute attributes.key?('cloud.resource_id')
          end

          def test_malformed_instance_data_counts_as_absent
            nitro
            write('/run/cloud-init/instance-data.json', '{not json')

            assert_equal({ 'cloud.provider' => 'aws', 'cloud.platform' => 'aws_ec2',
                           'host.id' => 'i-0123456789abcdef9', 'host.type' => 't3.small' },
                         detect(env: disabled_imds))
          end

          def test_a_failing_imds_client_keeps_what_the_files_gave
            nitro

            assert_equal 'i-0123456789abcdef9', detect(metadata: FakeMetadata.new(raise_error: true))['host.id']
          end

          def test_a_failing_ecs_client_adds_only_the_platform
            assert_equal({ 'cloud.provider' => 'aws', 'cloud.platform' => 'aws_ecs' },
                         detect(env: ecs_env, metadata: FakeMetadata.new(raise_error: true)))
          end

          def test_ecs_never_calls_imds
            nitro
            metadata = FakeMetadata.new(ecs: { container: {}, task: TASK })

            detect(env: ecs_env, metadata: metadata)

            assert_equal [[:ecs, 'http://169.254.170.2/v4/abc']], metadata.calls
          end

          def test_ecs_on_fargate_reports_no_host
            nitro

            attributes = detect(env: ecs_env, metadata: FakeMetadata.new(ecs: { container: {}, task: TASK }))

            refute attributes.key?('host.id')
            refute attributes.key?('host.type')
            assert_equal 'fargate', attributes['aws.ecs.launchtype']
          end

          def test_ecs_without_a_launch_type_falls_back_to_the_execution_environment
            nitro
            task = TASK.except('LaunchType')

            attributes = detect(env: ecs_env.merge('AWS_EXECUTION_ENV' => 'AWS_ECS_EC2'),
                                metadata: FakeMetadata.new(ecs: { container: {}, task: task }))

            assert_equal 'i-0123456789abcdef9', attributes['host.id']
            refute attributes.key?('aws.ecs.launchtype')
          end

          def test_ecs_cluster_arn_is_kept_as_given
            attributes = detect(env: ecs_env, metadata: FakeMetadata.new(ecs: { container: {}, task: TASK }))

            assert_equal 'arn:aws:ecs:us-west-2:123456789012:cluster/cluster', attributes['aws.ecs.cluster.arn']
            assert_equal '0123456789abcdef', attributes['aws.ecs.task.id']
          end

          def test_ecs_empty_service_name_is_left_out
            task = TASK.merge('ServiceName' => '')

            attributes = detect(env: ecs_env, metadata: FakeMetadata.new(ecs: { container: {}, task: task }))

            refute attributes.key?('aws.ecs.service.name')
          end

          def test_ecs_image_reference_parsing
            {
              'registry.example.com:5000/app' => ['registry.example.com:5000/app', nil],
              'registry.example.com:5000/app:1.2' => ['registry.example.com:5000/app', ['1.2']],
              'app@sha256:0123' => ['app', nil],
              'app:1.2@sha256:0123' => ['app', ['1.2']]
            }.each do |image, (name, tags)|
              attributes = detect(env: ecs_env,
                                  metadata: FakeMetadata.new(ecs: { container: { 'Image' => image }, task: TASK }))

              assert_equal name, attributes['container.image.name'], image
              assert_equal(tags, attributes['container.image.tags'], image) if tags
              refute(attributes.key?('container.image.tags'), image) unless tags
            end
          end

          def test_ecs_log_arns_use_the_log_region
            container = { 'LogDriver' => 'awslogs',
                          'LogOptions' => { 'awslogs-group' => '/g', 'awslogs-region' => 'eu-west-1' } }

            attributes = detect(env: ecs_env, metadata: FakeMetadata.new(ecs: { container: container, task: TASK }))

            assert_equal ['arn:aws:logs:eu-west-1:123456789012:log-group:/g'], attributes['aws.log.group.arns']
            refute attributes.key?('aws.log.stream.names')
            refute attributes.key?('aws.log.stream.arns')
          end

          def test_ecs_logs_need_the_awslogs_driver
            container = { 'LogDriver' => 'json-file', 'LogOptions' => { 'awslogs-group' => '/g' } }

            attributes = detect(env: ecs_env, metadata: FakeMetadata.new(ecs: { container: container, task: TASK }))

            refute attributes.key?('aws.log.group.names')
          end

          private

          def detect(env: {}, metadata: FakeMetadata.new)
            Detection.detect(root: @root, env: env, metadata: metadata)
          end

          def nitro
            write('/sys/class/dmi/id/sys_vendor', "Amazon EC2\n")
            write('/sys/class/dmi/id/board_asset_tag', "i-0123456789abcdef9\n")
            write('/sys/class/dmi/id/product_name', "t3.small\n")
          end

          def disabled_imds
            { 'AWS_EC2_METADATA_DISABLED' => 'true' }
          end

          def ecs_env
            { 'ECS_CONTAINER_METADATA_URI_V4' => 'http://169.254.170.2/v4/abc/' }
          end

          def write(path, content)
            file = File.join(@root, path)
            FileUtils.mkdir_p(File.dirname(file))
            File.write(file, content)
          end
        end
      end
    end
  end
end

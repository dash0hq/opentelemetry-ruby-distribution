# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'
require 'fileutils'
require 'tmpdir'
require 'dash0/opentelemetry/resource/gcp/detection'

module Dash0
  module OpenTelemetry
    module Resource
      module Gcp
        class DetectionTest < Minitest::Test
          # Records calls and answers with the given bodies.
          class FakeMetadata
            attr_reader :calls

            def initialize(answers = {}, raise_error: false)
              @answers = answers
              @raise_error = raise_error
              @calls = []
            end

            def get(base_url, paths)
              @calls << [base_url, paths]
              raise 'boom' if @raise_error

              @answers.slice(*paths)
            end
          end

          GCE_ANSWERS = {
            'project/project-id' => 'example-project',
            'instance/id' => '1234567890123456001',
            'instance/zone' => 'projects/123456789012/zones/europe-west4-b',
            'instance/name' => 'example-vm',
            'instance/hostname' => 'example-vm.europe-west4-b.c.example-project.internal',
            'instance/machine-type' => 'projects/123456789012/machineTypes/e2-small',
            'instance/image' => 'projects/debian-cloud/global/images/debian-12-bookworm-v20261208'
          }.freeze

          def setup
            @root = Dir.mktmpdir
          end

          def teardown
            FileUtils.remove_entry(@root)
          end

          def test_off_gcp_makes_no_call
            metadata = FakeMetadata.new

            assert_empty Detection.detect(root: @root, env: {}, metadata: metadata)
            assert_empty metadata.calls
          end

          def test_compute_engine_needs_a_google_product_name
            write_product_name("  Google Compute Engine\n")

            assert_equal :compute_engine, Detection.platform(root: @root, env: {})

            write_product_name("Standard PC (Q35 + ICH9, 2009)\n")

            assert_nil Detection.platform(root: @root, env: {})
          end

          def test_kubernetes_wins_over_every_other_check
            write_product_name('Google Compute Engine')
            env = { 'KUBERNETES_SERVICE_HOST' => '10.0.0.1', 'CLOUD_RUN_JOB' => 'job', 'GAE_SERVICE' => 'default' }

            assert_equal :kubernetes, Detection.platform(root: @root, env: env)
          end

          def test_out_of_scope_wins_over_cloud_run
            env = { 'CLOUD_RUN_WORKER_POOL' => 'pool', 'K_SERVICE' => 'svc', 'K_CONFIGURATION' => 'svc' }

            assert_equal :out_of_scope, Detection.platform(root: @root, env: env)
          end

          def test_a_cloud_run_function_is_a_service
            env = { 'FUNCTION_TARGET' => 'handler', 'K_SERVICE' => 'fn', 'K_CONFIGURATION' => 'fn',
                    'GAE_RUNTIME' => 'ruby33' }

            assert_equal :cloud_run_service, Detection.platform(root: @root, env: env)
          end

          def test_k_service_without_k_configuration_is_not_cloud_run
            assert_nil Detection.platform(root: @root, env: { 'K_SERVICE' => 'svc' })
          end

          def test_empty_variables_count_as_unset
            assert_nil Detection.platform(root: @root, env: { 'CLOUD_RUN_JOB' => ' ', 'GAE_SERVICE' => '' })
          end

          def test_metadata_host_defaults_to_the_link_local_address
            write_product_name('Google Compute Engine')
            metadata = FakeMetadata.new

            Detection.detect(root: @root, env: {}, metadata: metadata)

            assert_equal 'http://169.254.169.254', metadata.calls.first[0]
          end

          def test_metadata_host_takes_host_and_port
            write_product_name('Google Compute Engine')
            metadata = FakeMetadata.new

            Detection.detect(root: @root, env: { 'GCE_METADATA_HOST' => ' 10.1.2.3:8080 ' }, metadata: metadata)

            assert_equal 'http://10.1.2.3:8080', metadata.calls.first[0]
          end

          def test_cloud_run_requests_only_its_paths
            metadata = FakeMetadata.new

            Detection.detect(root: @root, env: { 'K_SERVICE' => 's', 'K_CONFIGURATION' => 's' }, metadata: metadata)

            assert_equal [%w[project/project-id instance/id instance/region]], metadata.calls.map(&:last)
          end

          def test_compute_engine_attributes
            write_product_name('Google Compute Engine')

            attributes = Detection.detect(root: @root, env: {}, metadata: FakeMetadata.new(GCE_ANSWERS))

            assert_equal 'europe-west4', attributes['cloud.region']
            assert_equal 'europe-west4-b', attributes['cloud.availability_zone']
            assert_equal '//compute.googleapis.com/projects/example-project/zones/europe-west4-b/instances/example-vm',
                         attributes['cloud.resource_id']
            assert_equal 'e2-small', attributes['host.type']
            assert_equal 'debian-12-bookworm-v20261208', attributes['host.image.name']
            assert_empty attributes.keys.grep(/instance_group_manager/)
          end

          def test_compute_engine_without_an_instance_name_has_no_resource_id
            write_product_name('Google Compute Engine')

            attributes = Detection.detect(
              root: @root, env: {}, metadata: FakeMetadata.new(GCE_ANSWERS.except('instance/name'))
            )

            refute attributes.key?('cloud.resource_id')
            refute attributes.key?('host.name')
            assert_equal 'europe-west4-b', attributes['cloud.availability_zone']
          end

          def test_created_by_of_another_shape_gives_no_group
            write_product_name('Google Compute Engine')
            answers = GCE_ANSWERS.merge(
              'instance/attributes/created-by' => 'projects/1/zones/us-central1-a/instanceGroups/example'
            )

            attributes = Detection.detect(root: @root, env: {}, metadata: FakeMetadata.new(answers))

            assert_empty attributes.keys.grep(/instance_group_manager/)
          end

          def test_blank_bodies_count_as_absent
            write_product_name('Google Compute Engine')
            answers = GCE_ANSWERS.merge('instance/name' => " \n", 'instance/image' => 'projects/x/global/images/')

            attributes = Detection.detect(root: @root, env: {}, metadata: FakeMetadata.new(answers))

            refute attributes.key?('host.name')
            refute attributes.key?('host.image.name')
          end

          def test_a_failing_metadata_client_keeps_what_the_environment_gave
            env = { 'K_SERVICE' => 'svc', 'K_CONFIGURATION' => 'svc', 'K_REVISION' => 'svc-00001' }

            attributes = Detection.detect(root: @root, env: env, metadata: FakeMetadata.new(raise_error: true))

            assert_equal(
              { 'cloud.provider' => 'gcp', 'cloud.platform' => 'gcp_cloud_run', 'faas.name' => 'svc',
                'faas.version' => 'svc-00001' },
              attributes
            )
          end

          def test_task_index_must_be_a_decimal_integer
            %w[1.5 0x1 abc].each do |value|
              attributes = Detection.detect(
                root: @root, env: { 'CLOUD_RUN_JOB' => 'job', 'CLOUD_RUN_TASK_INDEX' => value },
                metadata: FakeMetadata.new
              )

              refute attributes.key?('gcp.cloud_run.job.task_index'), value
            end
          end

          def test_task_index_is_an_integer
            attributes = Detection.detect(
              root: @root, env: { 'CLOUD_RUN_JOB' => 'job', 'CLOUD_RUN_TASK_INDEX' => '08' },
              metadata: FakeMetadata.new
            )

            assert_equal 8, attributes['gcp.cloud_run.job.task_index']
          end

          private

          def write_product_name(content)
            file = File.join(@root, 'sys/class/dmi/id/product_name')
            FileUtils.mkdir_p(File.dirname(file))
            File.write(file, content)
          end
        end
      end
    end
  end
end

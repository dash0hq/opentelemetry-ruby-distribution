# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'dash0/opentelemetry/resource/cloud'

module Dash0
  module OpenTelemetry
    module Resource
      module Gcp
        # GCP resource detection for the `dash0_gcp` detector, independent of the
        # OpenTelemetry SDK.
        #
        # `platform` decides the platform from local state only (files and
        # environment variables), in this order, and stops at the first match:
        #
        # 1. Kubernetes: add nothing, the Dash0 operator sets the attributes.
        # 2. Cloud Functions (1st gen), App Engine, Cloud Run worker pools and
        #    instances: add nothing, the upstream GCP detector stays.
        # 3. Cloud Run job.
        # 4. Cloud Run service, which includes Cloud Run functions.
        # 5. Compute Engine: the DMI product name starts with `Google`.
        #
        # No network call happens before the platform is known. Cloud Run and
        # Compute Engine then need the metadata server for the project ID and the
        # rest. All inputs are injected, so tests run against a fake filesystem
        # root and a fake metadata client.
        module Detection
          extend Cloud

          PRODUCT_NAME_FILE = '/sys/class/dmi/id/product_name'
          DEFAULT_METADATA_HOST = '169.254.169.254'

          PROJECT_ID_PATH = 'project/project-id'
          INSTANCE_ID_PATH = 'instance/id'
          INSTANCE_REGION_PATH = 'instance/region'
          INSTANCE_ZONE_PATH = 'instance/zone'
          INSTANCE_NAME_PATH = 'instance/name'
          INSTANCE_HOSTNAME_PATH = 'instance/hostname'
          INSTANCE_MACHINE_TYPE_PATH = 'instance/machine-type'
          INSTANCE_IMAGE_PATH = 'instance/image'
          INSTANCE_CREATED_BY_PATH = 'instance/attributes/created-by'

          CLOUD_RUN_PATHS = [PROJECT_ID_PATH, INSTANCE_ID_PATH, INSTANCE_REGION_PATH].freeze
          COMPUTE_ENGINE_PATHS = [
            PROJECT_ID_PATH, INSTANCE_ID_PATH, INSTANCE_ZONE_PATH, INSTANCE_NAME_PATH, INSTANCE_HOSTNAME_PATH,
            INSTANCE_MACHINE_TYPE_PATH, INSTANCE_IMAGE_PATH, INSTANCE_CREATED_BY_PATH
          ].freeze

          # https://cloud.google.com/compute/docs/instance-groups/getting-info-about-migs#checking_if_a_vm_instance_is_part_of_a_mig
          CREATED_BY_MIG_PATTERN = %r{\Aprojects/[^/]+/(zones|regions)/([^/]+)/instanceGroupManagers/([^/]+)\z}

          module_function

          # Detects the GCP platform the process runs on and the attributes that
          # describe it. Never raises.
          #
          # @param root [String] the directory that absolute paths such as
          #   /etc/hosts resolve against; '/' outside tests
          # @param env [Hash{String => String}] the environment
          # @param metadata [#get] the metadata client
          # @return [Hash{String => String, Integer}] the attributes
          def detect(root:, env:, metadata:)
            case platform(root: root, env: env)
            when :cloud_run_job
              detect_cloud_run(env, metadata, 'jobs', {
                                 'faas.name' => present(env['CLOUD_RUN_JOB']),
                                 'gcp.cloud_run.job.execution' => present(env['CLOUD_RUN_EXECUTION']),
                                 'gcp.cloud_run.job.task_index' => task_index(env['CLOUD_RUN_TASK_INDEX'])
                               })
            when :cloud_run_service
              detect_cloud_run(env, metadata, 'services', {
                                 'faas.name' => present(env['K_SERVICE']),
                                 'faas.version' => present(env['K_REVISION'])
                               })
            when :compute_engine
              detect_compute_engine(env, metadata)
            else
              {}
            end
          rescue StandardError
            {}
          end

          # Returns the platform from local state only, by the first check that
          # matches, or nil if none does.
          #
          # @return [Symbol, nil] :kubernetes, :out_of_scope, :cloud_run_job,
          #   :cloud_run_service or :compute_engine
          def platform(root:, env:)
            set = ->(name) { !present(env[name]).nil? }
            return :kubernetes if kubernetes?(root, env)
            return :out_of_scope if out_of_scope?(env)
            return :cloud_run_job if set.call('CLOUD_RUN_JOB')
            return :cloud_run_service if set.call('K_SERVICE') && set.call('K_CONFIGURATION')
            return :compute_engine if present(read_file(root, PRODUCT_NAME_FILE))&.start_with?('Google')

            nil
          end

          # Whether the variables say Cloud Functions (1st gen), App Engine, a Cloud
          # Run worker pool or a Cloud Run instance, which `dash0_gcp` leaves to the
          # upstream detector.
          def out_of_scope?(env)
            set = ->(name) { !present(env[name]).nil? }
            (set.call('FUNCTION_TARGET') && !set.call('K_CONFIGURATION')) ||
              %w[GAE_SERVICE CLOUD_RUN_WORKER_POOL CLOUD_RUN_INSTANCE].any?(&set)
          end

          def detect_cloud_run(env, metadata, collection, from_env)
            attributes = { 'cloud.provider' => 'gcp', 'cloud.platform' => 'gcp_cloud_run' }.merge(from_env.compact)
            answered = fetch(env, metadata, CLOUD_RUN_PATHS)
            project = answered[PROJECT_ID_PATH]
            region = last_segment(answered[INSTANCE_REGION_PATH])
            name = attributes['faas.name']
            attributes.merge!(
              {
                'cloud.account.id' => project,
                'cloud.region' => region,
                'faas.instance' => answered[INSTANCE_ID_PATH]
              }.compact
            )
            if project && region && name
              attributes['cloud.resource_id'] =
                "//run.googleapis.com/projects/#{project}/locations/#{region}/#{collection}/#{name}"
            end
            attributes
          end

          def detect_compute_engine(env, metadata)
            answered = fetch(env, metadata, COMPUTE_ENGINE_PATHS)
            project = answered[PROJECT_ID_PATH]
            zone = last_segment(answered[INSTANCE_ZONE_PATH])
            name = answered[INSTANCE_NAME_PATH]
            attributes = {
              'cloud.provider' => 'gcp',
              'cloud.platform' => 'gcp_compute_engine',
              'cloud.account.id' => project,
              'cloud.region' => region_of_zone(zone),
              'cloud.availability_zone' => zone
            }.compact
            if project && zone && name
              attributes['cloud.resource_id'] =
                "//compute.googleapis.com/projects/#{project}/zones/#{zone}/instances/#{name}"
            end
            attributes.merge!(
              {
                'host.id' => answered[INSTANCE_ID_PATH],
                'host.name' => name,
                'host.type' => last_segment(answered[INSTANCE_MACHINE_TYPE_PATH]),
                'host.image.name' => last_segment(answered[INSTANCE_IMAGE_PATH]),
                'gcp.gce.instance.name' => name,
                'gcp.gce.instance.hostname' => answered[INSTANCE_HOSTNAME_PATH]
              }.compact
            )
            attributes.merge(instance_group_manager(answered[INSTANCE_CREATED_BY_PATH]))
          end

          # Returns the trimmed, non-empty body of each path that answered.
          def fetch(env, metadata, paths)
            answered = metadata.get(metadata_base_url(env), paths) || {}
            answered.transform_values { |body| present(body) }.compact
          rescue StandardError
            {}
          end

          # Returns the metadata server's base URL from GCE_METADATA_HOST (a host
          # or host:port), or the link-local address.
          def metadata_base_url(env)
            "http://#{present(env['GCE_METADATA_HOST']) || DEFAULT_METADATA_HOST}"
          end

          def instance_group_manager(created_by)
            match = CREATED_BY_MIG_PATTERN.match(created_by.to_s)
            return {} if match.nil?

            location_type, location, name = match.captures
            location_key = location_type == 'zones' ? 'zone' : 'region'
            {
              'gcp.gce.instance_group_manager.name' => name,
              "gcp.gce.instance_group_manager.#{location_key}" => location
            }
          end

          # Returns the region a zone such as us-central1-a belongs to.
          def region_of_zone(zone)
            dash = zone&.rindex('-')
            dash&.positive? ? zone[0...dash] : nil
          end

          def task_index(value)
            index = present(value)
            index&.match?(/\A-?\d+\z/) ? Integer(index, 10) : nil
          end

          def last_segment(value)
            return nil if value.nil?

            present(value[((value.rindex('/') || -1) + 1)..])
          end
        end
      end
    end
  end
end

# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'json'

module Dash0
  module OpenTelemetry
    module Resource
      module Aws
        # AWS resource detection for the `dash0_aws` detector, independent of the
        # OpenTelemetry SDK.
        #
        # `detect` decides the platform from local state only (files and
        # environment variables), in this order, and stops at the first match:
        #
        # 1. Kubernetes: add nothing, the Dash0 operator sets the attributes.
        # 2. Lambda: add nothing; Lambda is out of scope.
        # 3. ECS: one round of calls to the task metadata endpoint.
        # 4. EC2: DMI files and cloud-init's instance-data.json, then IMDSv2 only
        #    for what the files lack.
        #
        # No network call happens before the platform is known. All inputs are
        # injected, so tests run against a fake filesystem root and a fake
        # metadata endpoint.
        module Detection
          KUBERNETES_HOSTS_HEADER = '# Kubernetes-managed hosts file'
          DMI_DIRECTORY = '/sys/class/dmi/id'
          HYPERVISOR_UUID_FILE = '/sys/hypervisor/uuid'
          INSTANCE_DATA_FILE = '/run/cloud-init/instance-data.json'
          DEFAULT_IMDS_ENDPOINT = 'http://169.254.169.254'
          NITRO_VENDOR = 'Amazon EC2'
          XEN_VENDOR = 'Xen'

          # The EC2 identity fields, from the files or IMDS.
          Ec2Identity = Struct.new(
            :account_id, :region, :availability_zone, :instance_id, :instance_type, :image_id, :arn_partition,
            :host_name, keyword_init: true
          ) do
            # Returns a copy with the given identity's values in place of missing ones.
            def fill_from(other)
              Ec2Identity.new(**to_h.merge(other.to_h) { |_key, mine, theirs| mine || theirs })
            end

            def lacks_identity_document_fields?
              [account_id, region, availability_zone, instance_id, instance_type, image_id].any?(&:nil?)
            end
          end

          # The DMI fields the checks and attributes read.
          Dmi = Struct.new(:sys_vendor, :bios_version, :board_asset_tag, :product_name, keyword_init: true)

          # A parsed ARN.
          Arn = Data.define(:partition, :region, :account, :resource)

          module_function

          # Detects the AWS platform the process runs on and the attributes that
          # describe it. Never raises.
          #
          # @param root [String] the directory that absolute paths such as
          #   /etc/hosts resolve against; '/' outside tests
          # @param env [Hash{String => String}] the environment
          # @param metadata [#ecs_metadata, #imds] the metadata client
          # @return [Hash{String => String, Array<String>}] the attributes
          def detect(root:, env:, metadata:)
            return {} if kubernetes?(root, env) || present(env['AWS_LAMBDA_FUNCTION_NAME'])

            ecs_uri = present(env['ECS_CONTAINER_METADATA_URI_V4'])
            return detect_ecs(root, env, metadata, ecs_uri) if ecs_uri

            dmi = read_dmi(root)
            return detect_ec2(root, env, metadata, dmi) if ec2?(root, dmi)

            {}
          rescue StandardError
            {}
          end

          def kubernetes?(root, env)
            return true if present(env['KUBERNETES_SERVICE_HOST'])

            hosts = read_file(root, '/etc/hosts')
            !hosts.nil? && hosts.start_with?(KUBERNETES_HOSTS_HEADER)
          end

          def read_dmi(root)
            read = ->(name) { present(read_file(root, "#{DMI_DIRECTORY}/#{name}")) }
            Dmi.new(
              sys_vendor: read.call('sys_vendor'),
              bios_version: read.call('bios_version'),
              board_asset_tag: read.call('board_asset_tag'),
              product_name: read.call('product_name')
            )
          end

          def ec2?(root, dmi)
            return true if dmi.sys_vendor == NITRO_VENDOR
            return false unless dmi.sys_vendor == XEN_VENDOR
            return true if dmi.bios_version&.end_with?('.amazon')

            hypervisor_uuid = present(read_file(root, HYPERVISOR_UUID_FILE))
            !hypervisor_uuid.nil? && hypervisor_uuid.downcase.start_with?('ec2')
          end

          # Returns host.id and host.type from the DMI files, which only Nitro
          # instances fill in.
          def host_from_dmi(dmi)
            return {} unless dmi.sys_vendor == NITRO_VENDOR

            attributes = {}
            attributes['host.id'] = dmi.board_asset_tag if dmi.board_asset_tag&.start_with?('i-')
            attributes['host.type'] = dmi.product_name if dmi.product_name
            attributes
          end

          def detect_ec2(root, env, metadata, dmi)
            host = host_from_dmi(dmi)
            from_files = Ec2Identity.new(instance_id: host['host.id'], instance_type: host['host.type'])
                                    .fill_from(identity_from_instance_data(root))
            identity = from_files
            if imds_allowed?(env) && needs_imds?(from_files)
              identity = from_files.fill_from(identity_from_imds(fetch_imds(env, metadata, from_files)))
            end
            { 'cloud.provider' => 'aws', 'cloud.platform' => 'aws_ec2' }.merge(ec2_attributes(identity))
          end

          def fetch_imds(env, metadata, from_files)
            metadata.imds(
              imds_endpoint(env),
              identity_document: from_files.lacks_identity_document_fields?,
              hostname: from_files.host_name.nil?,
              partition: from_files.arn_partition.nil?
            ) || {}
          rescue StandardError
            {}
          end

          def needs_imds?(identity)
            identity.lacks_identity_document_fields? || identity.host_name.nil? || identity.arn_partition.nil?
          end

          def imds_allowed?(env)
            present(env['AWS_EC2_METADATA_DISABLED'])&.downcase != 'true'
          end

          def imds_endpoint(env)
            (present(env['AWS_EC2_METADATA_SERVICE_ENDPOINT']) || DEFAULT_IMDS_ENDPOINT).sub(%r{/+\z}, '')
          end

          def identity_from_instance_data(root)
            content = read_file(root, INSTANCE_DATA_FILE)
            return Ec2Identity.new if content.nil?

            data = JSON.parse(content)
            return Ec2Identity.new unless data.is_a?(Hash)

            v1 = dig(data, 'v1')
            document = dig(data, 'ds', 'dynamic', 'instance-identity', 'document')
            meta_data = dig(data, 'ds', 'meta-data')
            Ec2Identity.new(
              account_id: str(dig(document, 'accountId')),
              region: str(dig(v1, 'region')),
              availability_zone: str(dig(v1, 'availability_zone')),
              instance_id: str(dig(v1, 'instance_id')),
              instance_type: str(dig(document, 'instanceType')),
              image_id: str(dig(document, 'imageId')),
              arn_partition: str(dig(meta_data, 'services', 'partition')),
              host_name: str(dig(meta_data, 'hostname'))
            )
          rescue JSON::ParserError
            Ec2Identity.new
          end

          def identity_from_imds(imds)
            document = imds[:identity_document]
            Ec2Identity.new(
              account_id: str(dig(document, 'accountId')),
              region: str(dig(document, 'region')),
              availability_zone: str(dig(document, 'availabilityZone')),
              instance_id: str(dig(document, 'instanceId')),
              instance_type: str(dig(document, 'instanceType')),
              image_id: str(dig(document, 'imageId')),
              arn_partition: str(imds[:partition]),
              host_name: str(imds[:hostname])
            )
          end

          def ec2_attributes(identity)
            attributes = {
              'cloud.region' => identity.region,
              'cloud.availability_zone' => identity.availability_zone,
              'cloud.account.id' => identity.account_id,
              'host.id' => identity.instance_id,
              'host.type' => identity.instance_type,
              'host.image.id' => identity.image_id,
              'host.name' => identity.host_name
            }.compact
            if identity.arn_partition && identity.region && identity.account_id && identity.instance_id
              attributes['cloud.resource_id'] =
                "arn:#{identity.arn_partition}:ec2:#{identity.region}:#{identity.account_id}:" \
                "instance/#{identity.instance_id}"
            end
            attributes
          end

          def detect_ecs(root, env, metadata, uri)
            attributes = { 'cloud.provider' => 'aws', 'cloud.platform' => 'aws_ecs' }
            ecs = metadata.ecs_metadata(uri.sub(%r{/+\z}, ''))
            return attributes if ecs.nil?

            attributes.merge(ecs_attributes(ecs[:container], ecs[:task], root, env))
          rescue StandardError
            attributes
          end

          def ecs_attributes(container, task, root, env)
            task_arn_value = str(dig(task, 'TaskARN'))
            task_arn = parse_arn(task_arn_value)
            container_arn = str(dig(container, 'ContainerARN'))
            launch_type = str(dig(task, 'LaunchType'))
            image = parse_image(str(dig(container, 'Image')))

            attributes = {
              'cloud.region' => task_arn&.region,
              'cloud.account.id' => task_arn&.account,
              'cloud.availability_zone' => str(dig(task, 'AvailabilityZone')),
              'cloud.resource_id' => container_arn,
              'aws.ecs.container.arn' => container_arn,
              'aws.ecs.task.arn' => task_arn_value,
              'aws.ecs.task.id' => task_arn && last_segment(task_arn.resource),
              'aws.ecs.task.family' => str(dig(task, 'Family')),
              'aws.ecs.task.revision' => str(dig(task, 'Revision')),
              'aws.ecs.cluster.arn' => cluster_arn(str(dig(task, 'Cluster')), task_arn),
              'aws.ecs.launchtype' => launch_type&.downcase,
              'aws.ecs.service.name' => str(dig(task, 'ServiceName')),
              'container.id' => str(dig(container, 'DockerId')),
              'container.name' => str(dig(container, 'DockerName')),
              'container.image.id' => str(dig(container, 'ImageID')),
              'container.image.name' => image&.fetch(:name)
            }.compact
            attributes['container.image.tags'] = [image[:tag]] if image&.fetch(:tag)
            if dig(container, 'LogDriver') == 'awslogs'
              attributes.merge!(ecs_log_attributes(dig(container, 'LogOptions'), task_arn))
            end

            # On Fargate, the DMI files describe a host outside the customer's account.
            on_ec2 = launch_type ? launch_type == 'EC2' : env['AWS_EXECUTION_ENV'] == 'AWS_ECS_EC2'
            attributes.merge!(host_from_dmi(read_dmi(root))) if on_ec2
            attributes
          end

          def cluster_arn(cluster, task_arn)
            return nil if cluster.nil?
            return cluster if cluster.start_with?('arn:')
            return nil if task_arn.nil?

            "arn:#{task_arn.partition}:ecs:#{task_arn.region}:#{task_arn.account}:cluster/#{cluster}"
          end

          def parse_arn(value)
            return nil if value.nil?

            parts = value.split(':', 6)
            return nil if parts.length < 6 || parts[0] != 'arn'

            Arn.new(partition: parts[1], region: parts[3], account: parts[4], resource: parts[5])
          end

          # Splits an image reference into its name and tag, ignoring any digest.
          def parse_image(reference)
            return nil if reference.nil?

            without_digest = reference.split('@', 2).first.to_s
            colon = without_digest.rindex(':')
            slash = without_digest.rindex('/') || -1
            if colon && colon > slash
              { name: present(without_digest[0...colon]), tag: present(without_digest[(colon + 1)..]) }
            else
              { name: present(without_digest), tag: nil }
            end
          end

          def ecs_log_attributes(options, task_arn)
            group = str(dig(options, 'awslogs-group'))
            return {} if group.nil?

            stream = str(dig(options, 'awslogs-stream'))
            attributes = { 'aws.log.group.names' => [group] }
            attributes['aws.log.stream.names'] = [stream] if stream
            region = str(dig(options, 'awslogs-region')) || task_arn&.region
            if task_arn && region
              group_arn = "arn:#{task_arn.partition}:logs:#{region}:#{task_arn.account}:log-group:#{group}"
              attributes['aws.log.group.arns'] = [group_arn]
              attributes['aws.log.stream.arns'] = ["#{group_arn}:log-stream:#{stream}"] if stream
            end
            attributes
          end

          def last_segment(resource)
            segments = resource.split('/')
            segments.length > 1 ? present(segments.last) : nil
          end

          def read_file(root, absolute_path)
            File.read(File.join(root, absolute_path), encoding: 'utf-8')
          rescue StandardError
            nil
          end

          # Digs through nested hashes, returning nil where a level is not a hash.
          def dig(value, *keys)
            keys.reduce(value) { |current, key| current.is_a?(Hash) ? current[key] : nil }
          end

          def str(value)
            return value.to_s if value.is_a?(Integer)

            value.is_a?(String) ? present(value) : nil
          end

          def present(value)
            stripped = value&.strip
            stripped.nil? || stripped.empty? ? nil : stripped
          end
        end
      end
    end
  end
end

# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'dash0/opentelemetry/resource/cloud/metadata_request'

module Dash0
  module OpenTelemetry
    module Resource
      # Helpers shared by the cloud resource detectors (`dash0_aws`, `dash0_gcp`).
      module Cloud
        KUBERNETES_HOSTS_HEADER = '# Kubernetes-managed hosts file'

        module_function

        # Whether the process runs in a Kubernetes pod: KUBERNETES_SERVICE_HOST is
        # set, or /etc/hosts starts with the kubelet's header.
        def kubernetes?(root, env)
          return true if present(env['KUBERNETES_SERVICE_HOST'])

          hosts = read_file(root, '/etc/hosts')
          !hosts.nil? && hosts.start_with?(KUBERNETES_HOSTS_HEADER)
        end

        # Reads the file at the given absolute path below root, or returns nil if
        # it cannot be read.
        def read_file(root, absolute_path)
          File.read(File.join(root, absolute_path), encoding: 'utf-8')
        rescue StandardError
          nil
        end

        # Returns the value without surrounding whitespace, or nil if that leaves
        # nothing.
        def present(value)
          stripped = value&.strip
          stripped.nil? || stripped.empty? ? nil : stripped
        end

        # Returns the keys OTEL_RESOURCE_ATTRIBUTES sets, parsed as the SDK
        # parses them.
        def resource_attribute_keys_from_env
          ENV.fetch('OTEL_RESOURCE_ATTRIBUTES', '').split(',').filter_map do |pair|
            key, value = pair.split('=')
            key unless key.nil? || value.nil? || value.empty?
          end
        end
      end
    end
  end
end

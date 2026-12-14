# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'dash0/opentelemetry/resource/aws/detection'
require 'dash0/opentelemetry/resource/aws/metadata_client'

module Dash0
  module OpenTelemetry
    module Resource
      # The `dash0_aws` resource detector: `cloud.*`, `host.*`, `container.*` and
      # `aws.*` attributes on EC2 and ECS. On by default; adds nothing on
      # Kubernetes, on Lambda and off AWS.
      #
      # `OpenTelemetry::SDK` must be loaded before `detect` is called.
      module Aws
        NAME = 'dash0_aws'
        OPT_OUT_ENV = 'DASH0_AWS_RESOURCE_DETECTION'

        module_function

        # Whether `dash0_aws` runs, i.e. unless DASH0_AWS_RESOURCE_DETECTION=false.
        def enabled?
          !Environment.opted_out?(OPT_OUT_ENV)
        end

        # Detects the AWS resource. Empty when turned off. Never raises.
        #
        # @param except [Array<String>] attribute keys to leave out
        # @return [OpenTelemetry::SDK::Resources::Resource]
        def detect(except: [], root: '/', metadata: MetadataClient.new)
          attributes = enabled? ? Detection.detect(root: root, env: ENV.to_h, metadata: metadata) : {}
          ::OpenTelemetry::SDK::Resources::Resource.create(attributes.except(*except))
        rescue StandardError => e
          Dash0::OpenTelemetry.log_debug("AWS resource detection failed: #{e.message}")
          ::OpenTelemetry::SDK::Resources::Resource.create({})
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

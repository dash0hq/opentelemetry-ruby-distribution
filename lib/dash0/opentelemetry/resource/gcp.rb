# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'dash0/opentelemetry/resource/gcp/detection'
require 'dash0/opentelemetry/resource/gcp/metadata_client'

module Dash0
  module OpenTelemetry
    module Resource
      # The `dash0_gcp` resource detector: `cloud.*`, `host.*`, `faas.*` and
      # `gcp.*` attributes on Compute Engine and Cloud Run. On by default; adds
      # nothing on Kubernetes, on the GCP platforms it leaves to the upstream
      # detector, and off GCP.
      #
      # `OpenTelemetry::SDK` must be loaded before `detect` is called.
      module Gcp
        NAME = 'dash0_gcp'
        OPT_OUT_ENV = 'DASH0_GCP_RESOURCE_DETECTION'

        module_function

        # Whether `dash0_gcp` runs, i.e. unless DASH0_GCP_RESOURCE_DETECTION=false.
        def enabled?
          !Environment.opted_out?(OPT_OUT_ENV)
        end

        # Whether `dash0_gcp` takes the place of the upstream
        # `google_cloud_platform` detector: while it is on, except on the GCP
        # platforms it leaves to upstream.
        def replaces_upstream?
          enabled? && !Detection.out_of_scope?(ENV.to_h)
        end

        # Detects the GCP resource. Empty when turned off. Never raises.
        #
        # @param except [Array<String>] attribute keys to leave out
        # @return [OpenTelemetry::SDK::Resources::Resource]
        def detect(except: [], root: '/', metadata: MetadataClient.new)
          attributes = enabled? ? Detection.detect(root: root, env: ENV.to_h, metadata: metadata) : {}
          ::OpenTelemetry::SDK::Resources::Resource.create(attributes.except(*except))
        rescue StandardError => e
          Dash0::OpenTelemetry.log_debug("GCP resource detection failed: #{e.message}")
          ::OpenTelemetry::SDK::Resources::Resource.create({})
        end
      end
    end
  end
end

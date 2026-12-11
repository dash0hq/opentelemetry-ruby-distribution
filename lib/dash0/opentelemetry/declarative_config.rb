# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'dash0/opentelemetry/declarative_config/headers_list'
require 'dash0/opentelemetry/declarative_config/metrics'
require 'dash0/opentelemetry/declarative_config/metric_views'
require 'dash0/opentelemetry/declarative_config/resource_detectors'

module Dash0
  module OpenTelemetry
    # Wraps opentelemetry-config to support declarative configuration it does
    # not support yet. Each gap is filled only when upstream leaves it empty, so
    # the copies here become unused as upstream releases them, and can be deleted.
    module DeclarativeConfig
      module_function

      # Creates the SDK components described by a configuration model, adding the
      # providers opentelemetry-config does not build yet.
      #
      # @param model [OpenTelemetry::Config::Model::OpenTelemetryConfiguration]
      # @return [OpenTelemetry::Config::RubySDK]
      def create(model)
        default_the_sampler_to_always_on(model)
        sdk = ::OpenTelemetry::Config.create(model)
        return sdk if sdk.equal?(::OpenTelemetry::Config::NOOP_SDK)

        sdk.meter_provider ||= Metrics.build_meter_provider(model.meter_provider, sdk.resource)
        sdk
      end

      # Sets `tracer_provider.sampler` to `always_on` unless the file declares a
      # sampler, so an unsampled incoming parent does not make this process drop
      # its spans. A file without a `tracer_provider` gets no tracer provider, and
      # keeps none.
      #
      # @param model [OpenTelemetry::Config::Model::OpenTelemetryConfiguration]
      def default_the_sampler_to_always_on(model)
        tracer_provider = model.tracer_provider
        return if tracer_provider.nil? || tracer_provider.sampler

        tracer_provider.sampler = ::OpenTelemetry::Config::Model::Sampler.new(always_on: true)
      end

      # Installs the SDK components as the global OpenTelemetry state, including
      # the providers opentelemetry-config does not install yet.
      #
      # @param sdk [OpenTelemetry::Config::RubySDK]
      # @return [OpenTelemetry::Config::RubySDK] the same SDK handle
      def install(sdk)
        return sdk if sdk.equal?(::OpenTelemetry::Config::NOOP_SDK)

        ::OpenTelemetry::Config.install(sdk)
        install_meter_provider(sdk.meter_provider) if sdk.meter_provider
        sdk
      end

      # Installs the meter provider as the global and restarts its periodic
      # readers in forked child processes. Safe to repeat.
      def install_meter_provider(provider)
        ::OpenTelemetry.meter_provider = provider
        ::OpenTelemetry::SDK::Metrics::ForkHooks.attach!
      end
    end
  end
end

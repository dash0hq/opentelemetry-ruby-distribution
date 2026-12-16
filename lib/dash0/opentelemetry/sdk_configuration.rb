# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

module Dash0
  module OpenTelemetry
    # Configures the OpenTelemetry SDK with Dash0 defaults. Leans on the Ruby
    # SDK's env-driven configurator: once the endpoint/protocol defaults are set
    # and the exporter gems are required, `OpenTelemetry::SDK.configure` wires
    # up the OTLP exporters and processors from the environment. We own the
    # resource. Traces, metrics, and logs are all exported over OTLP/HTTP-protobuf
    # to the same collector base URL (`/v1/traces`, `/v1/metrics`, `/v1/logs`).
    #
    # Metrics and logs support activates simply by requiring their SDK gems: they
    # prepend `ConfiguratorPatch` modules that fill in the otherwise-empty
    # metrics/logs configuration hooks the base SDK calls during `configure`.
    module SdkConfiguration
      # OTLP is only supported over HTTP/protobuf in the Ruby SDK's default path.
      DEFAULT_PROTOCOL = 'http/protobuf'

      # Applied when OTEL_PROPAGATORS is unset. X-Ray comes after tracecontext so that,
      # when a request carries both headers, the X-Ray context wins; an X-Ray header
      # without a Parent (as an ALB adds) fails to extract and keeps the
      # tracecontext result.
      DEFAULT_PROPAGATORS = 'tracecontext,baggage,xray'
      PROPAGATORS_ENV = 'OTEL_PROPAGATORS'

      # When OTEL_TRACES_SAMPLER is unset, every span is recorded (always_on)
      # instead of the SDK default parentbased_always_on, so an unsampled
      # incoming parent does not make this process drop its spans.
      TRACES_SAMPLER_ENV = 'OTEL_TRACES_SAMPLER'

      # DASH0_DEBUG_PRINT_SPANS=true additionally prints every span to stdout.
      DEBUG_PRINT_SPANS_ENV = 'DASH0_DEBUG_PRINT_SPANS'

      # When the operator/injector mounts a Bundler-less gem bundle, its path is
      # exposed here and the distribution is responsible for putting the bundled
      # gems on the load path itself.
      ADDITIONAL_GEM_PATH_ENV = 'OTEL_RUBY_ADDITIONAL_GEM_PATH'

      # Comma-separated allowlist gems to NOT put on the load path (see
      # #disallowed_lib_names). Mirrors the upstream env var.
      DISALLOWED_LIB_PATH_ENV = 'DISALLOWED_LIB_PATH'

      # Non-`opentelemetry-*` gems from the bundle that the SDK closure requires at
      # load time and must therefore be on the load path: the OTLP exporter's
      # protobuf deps, plus `logger` (required by `opentelemetry-api`; a default gem
      # today, but a bundled gem from Ruby 4.0, at which point requiring it without
      # this entry would fail). Kept minimal to avoid shadowing the app's own gems.
      ADDITIONAL_LIB_GEM_ALLOWLIST = %w[googleapis-common-protos-types google-protobuf logger].freeze

      module_function

      # @param base_url [String] the Dash0 collector base URL. The generic
      #   `OTEL_EXPORTER_OTLP_ENDPOINT` is used (not a signal-specific variable),
      #   so each exporter appends its own `/v1/{traces,metrics,logs}` path.
      def apply(base_url:)
        configure_env_defaults(base_url)
        require_sdk_gems
        resource = build_resource

        ::OpenTelemetry::SDK.configure do |c|
          c.resource = resource
          c.propagators = default_propagators unless Environment.present?(PROPAGATORS_ENV)
        end
        default_sampler_to_always_on

        install_debug_span_printer if Environment.opted_in?(DEBUG_PRINT_SPANS_ENV)
      end

      # Configures the SDK from a declarative configuration file. The file is the
      # complete SDK configuration, so the env-driven defaults, the Dash0 resource,
      # and the debug span printer do not apply.
      #
      # @param path [String] path to the declarative configuration file
      # @return [OpenTelemetry::Config::RubySDK, nil] the installed SDK, or nil
      #   when the file disables it
      # @raise [StandardError] when the file cannot be loaded
      def apply_config_file(path)
        require_sdk_gems
        require 'opentelemetry-config'
        DeclarativeConfig::ResourceDetectors.install
        DeclarativeConfig::HeadersList.install

        model = ::OpenTelemetry::Config.parse(path)
        raise "could not load the configuration file #{path}" unless model

        sdk = DeclarativeConfig.install(DeclarativeConfig.create(model))
        sdk unless sdk.equal?(::OpenTelemetry::Config::NOOP_SDK)
      end

      def configure_env_defaults(base_url)
        Environment.set_default('OTEL_EXPORTER_OTLP_ENDPOINT', base_url)
        Environment.set_default('OTEL_EXPORTER_OTLP_PROTOCOL', DEFAULT_PROTOCOL)
      end

      # The DEFAULT_PROPAGATORS instances. Set on the configurator rather than in
      # ENV so child processes, which may lack an X-Ray propagator, don't inherit it.
      def default_propagators
        [
          ::OpenTelemetry::Trace::Propagation::TraceContext.text_map_propagator,
          ::OpenTelemetry::Baggage::Propagation.text_map_propagator,
          ::OpenTelemetry::Propagator::XRay.text_map_propagator
        ]
      end

      # Set on the tracer provider rather than in ENV, like the propagators, so
      # child processes do not inherit it. The SDK configurator has no sampler
      # setting, and no span is started between `configure` and this call.
      # Skipped when `configure` installed no SDK tracer provider, as with
      # OTEL_SDK_DISABLED=true.
      def default_sampler_to_always_on
        return if Environment.present?(TRACES_SAMPLER_ENV)

        tracer_provider = ::OpenTelemetry.tracer_provider
        return unless tracer_provider.is_a?(::OpenTelemetry::SDK::Trace::TracerProvider)

        tracer_provider.sampler = ::OpenTelemetry::SDK::Trace::Samplers::ALWAYS_ON
      end

      def require_sdk_gems
        wire_additional_gem_path
        require 'opentelemetry-sdk'
        require 'opentelemetry-metrics-sdk'
        require 'opentelemetry-logs-sdk'
        require 'opentelemetry-exporter-otlp'
        require 'opentelemetry-exporter-otlp-metrics'
        require 'opentelemetry-exporter-otlp-logs'
        require 'opentelemetry-propagator-xray'
        require 'opentelemetry-resource-detector-container'
        # Populate the instrumentation registry so the installer can sweep it.
        require 'opentelemetry-instrumentation-all'
      end

      # In the injected (Bundler-less) environment the OpenTelemetry gems live only
      # under OTEL_RUBY_ADDITIONAL_GEM_PATH; put their `lib` directories on the load
      # path so the requires above resolve. A no-op when the variable is unset
      # (e.g. running under Bundler, where the gems are already resolvable).
      def wire_additional_gem_path
        gem_path = ENV.fetch(ADDITIONAL_GEM_PATH_ENV, nil)
        return if gem_path.nil? || !Dir.exist?(gem_path)

        allowlist = ADDITIONAL_LIB_GEM_ALLOWLIST - disallowed_lib_names
        Dir.glob(File.join(gem_path, 'gems', '*')).each do |gem_dir|
          next unless on_load_path?(File.basename(gem_dir), allowlist)

          lib = File.join(gem_dir, 'lib')
          $LOAD_PATH.unshift(lib) if Dir.exist?(lib) && !$LOAD_PATH.include?(lib)
        end
      end

      # Gems opted out of via DISALLOWED_LIB_PATH (comma-separated).
      def disallowed_lib_names
        ENV.fetch(DISALLOWED_LIB_PATH_ENV, '').split(',').map(&:strip).reject(&:empty?)
      end

      def on_load_path?(gem_dir_name, allowlist)
        gem_dir_name.start_with?('opentelemetry-') ||
          allowlist.any? { |name| gem_dir_name.start_with?("#{name}-") }
      end

      # Adds a console span exporter *after* configure. It must not be added inside
      # the configure block: the SDK configurator only builds the env-driven OTLP
      # exporter when no span processor was registered manually, so adding one
      # there would silently disable OTLP export. Appending to the already-built
      # provider keeps OTLP and adds console output alongside it.
      def install_debug_span_printer
        ::OpenTelemetry.tracer_provider.add_span_processor(
          ::OpenTelemetry::SDK::Trace::Export::SimpleSpanProcessor.new(
            ::OpenTelemetry::SDK::Trace::Export::ConsoleSpanExporter.new
          )
        )
      end

      # Builds the resource merged onto the SDK's default resource (process, SDK,
      # and service-name-from-env attributes) by the configurator. Beyond the
      # distro identity, this runs the upstream container detector plus the
      # custom Dash0 detectors. On key conflicts the later `merge` argument wins;
      # distro attributes are applied last so they always take effect.
      # `dash0_aws` and `dash0_gcp` run after the generic detectors and leave out
      # the keys OTEL_RESOURCE_ATTRIBUTES sets, which the configurator would
      # otherwise overwrite with them.
      def build_resource
        user_keys = Resource::Cloud.resource_attribute_keys_from_env
        ::OpenTelemetry::SDK::Resources::Resource.create({})
                                                 .merge(::OpenTelemetry::Resource::Detector::Container.detect)
                                                 .merge(Resource::KubernetesPod.detect)
                                                 .merge(Resource::ServiceNameFallback.detect)
                                                 .merge(Resource::Aws.detect(except: user_keys))
                                                 .merge(Resource::Gcp.detect(except: user_keys))
                                                 .merge(Resource::Distribution.detect)
      end
    end
  end
end

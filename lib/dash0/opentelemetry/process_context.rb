# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'dash0/opentelemetry/environment'
require 'dash0/opentelemetry/process_context/encoder'

module Dash0
  module OpenTelemetry
    # Publishes the SDK's resource as an OpenTelemetry process context (OTEP
    # 4719), so an eBPF profiler on the same host can attribute this process's
    # profiles to the same service as its other signals. Linux only.
    module ProcessContext
      ENABLED_ENV = 'DASH0_PROCESS_CONTEXT'
      UPSTREAM_ENABLED_ENV = 'OTEL_EXPERIMENTAL_PROCESS_CONTEXT_ENABLED'

      # The largest payload the OpenTelemetry eBPF profiler reads.
      MAX_PAYLOAD_BYTES = 65_536

      NATIVE_DIR = File.join(__dir__, 'process_context', 'native')

      class << self
        # Publishes the resource of the installed SDK, replacing an earlier
        # publication. Forked children publish a copy on their own. Never raises.
        #
        # @param attributes [Hash] attributes for the reader that are not part of
        #   the resource
        # @return [Boolean] whether the context was published
        def publish(attributes: {})
          return false unless enabled?

          resource = sdk_resource
          return false unless resource && load_native

          payload = Encoder.encode(resource.attribute_enumerator.to_h, attributes)
          if payload.bytesize > MAX_PAYLOAD_BYTES
            return not_published("the resource takes #{payload.bytesize} bytes, more than #{MAX_PAYLOAD_BYTES}")
          end

          errno = Native.publish(payload)
          errno.zero? || not_published(SystemCallError.new(nil, errno).message)
        rescue StandardError, ScriptError => e
          not_published(e.message)
        end

        def enabled?
          !Environment.opted_out?(ENABLED_ENV) && !Environment.opted_out?(UPSTREAM_ENABLED_ENV)
        end

        # The native library for the running Ruby's architecture and libc.
        def native_library(config = RbConfig::CONFIG)
          libc = config['host_os'].include?('musl') ? 'musl' : 'gnu'
          File.join(NATIVE_DIR, "#{config['host_cpu']}-linux-#{libc}", 'dash0_process_context.so')
        end

        def supported_platform?
          RUBY_ENGINE == 'ruby' && RbConfig::CONFIG['host_os'].start_with?('linux')
        end

        private

        # nil when no SDK is installed, as with OTEL_SDK_DISABLED=true.
        def sdk_resource
          %i[tracer_provider meter_provider logger_provider].each do |name|
            next unless ::OpenTelemetry.respond_to?(name)

            provider = ::OpenTelemetry.public_send(name)
            return provider.resource if provider.respond_to?(:resource)
          end
          nil
        end

        def load_native
          return false unless supported_platform?

          path = native_library
          return not_published("no native library at #{path}") unless File.file?(path)

          require path
          true
        end

        def not_published(reason) # rubocop:disable Naming/PredicateMethod
          Dash0::OpenTelemetry.log_debug("Process context not published: #{reason}.")
          false
        end
      end
    end
  end
end

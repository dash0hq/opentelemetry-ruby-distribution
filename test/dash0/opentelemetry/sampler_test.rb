# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'
require 'dash0/opentelemetry'

module Dash0
  module OpenTelemetry
    class SamplerTest < Minitest::Test
      include TestHelpers

      BOOT_ENV = { 'DASH0_OTEL_COLLECTOR_BASE_URL' => 'http://localhost:4318' }.freeze

      TRACER_PROVIDER = <<~YAML
        tracer_provider:
          processors:
            - simple:
                exporter:
                  console: {}
      YAML

      def test_records_spans_under_an_unsampled_parent_by_default
        result = run_in_subprocess(BOOT_ENV) do
          require 'dash0-opentelemetry'
          child_of_unsampled_parent
        end

        refute result[:error], result[:error]
        assert_equal 'AlwaysOnSampler', result[:sampler]
        assert result[:recording], 'a span under an unsampled parent must be recorded'
        assert result[:sampled], 'a span under an unsampled parent must be sampled'
      end

      def test_default_does_not_leak_into_child_processes
        result = run_in_subprocess(BOOT_ENV) do
          require 'dash0-opentelemetry'
          child = IO.popen(['ruby', '-e', 'print ENV.fetch("OTEL_TRACES_SAMPLER", "unset")'], &:read)
          { env: ENV.fetch('OTEL_TRACES_SAMPLER', nil), child: child }
        end

        refute result[:error], result[:error]
        assert_nil result[:env]
        assert_equal 'unset', result[:child]
      end

      def test_honors_an_explicit_otel_traces_sampler
        result = run_in_subprocess(BOOT_ENV.merge('OTEL_TRACES_SAMPLER' => 'parentbased_always_on')) do
          require 'dash0-opentelemetry'
          child_of_unsampled_parent
        end

        refute result[:error], result[:error]
        assert_match(/\AParentBased\{root=AlwaysOnSampler/, result[:sampler])
        refute result[:recording], 'the parent-based sampler must drop a span under an unsampled parent'
      end

      def test_boots_when_the_sdk_is_disabled
        result = run_in_subprocess(BOOT_ENV.merge('OTEL_SDK_DISABLED' => 'true')) do
          require 'dash0-opentelemetry'
          {
            booted: Dash0::OpenTelemetry::Boot.booted?,
            tracer_provider_class: ::OpenTelemetry.tracer_provider.class.name
          }
        end

        refute result[:error], result[:error]
        assert result[:booted], 'the distribution must boot when OTEL_SDK_DISABLED=true'
        refute_equal 'OpenTelemetry::SDK::Trace::TracerProvider', result[:tracer_provider_class]
      end

      def test_config_file_without_a_sampler_records_spans_under_an_unsampled_parent
        result = run_in_subprocess('OTEL_CONFIG_FILE' => write_config_file(<<~YAML)) do
          file_format: "1.0"
          #{TRACER_PROVIDER}
        YAML
          require 'dash0-opentelemetry'
          child_of_unsampled_parent
        end

        refute result[:error], result[:error]
        assert_equal 'AlwaysOnSampler', result[:sampler]
        assert result[:recording], 'a span under an unsampled parent must be recorded'
        assert result[:sampled], 'a span under an unsampled parent must be sampled'
      end

      def test_config_file_sampler_wins
        result = run_in_subprocess('OTEL_CONFIG_FILE' => write_config_file(<<~YAML)) do
          file_format: "1.0"
          #{TRACER_PROVIDER}
            sampler:
              parent_based:
                root:
                  always_on: {}
        YAML
          require 'dash0-opentelemetry'
          child_of_unsampled_parent
        end

        refute result[:error], result[:error]
        assert_match(/\AParentBased\{root=AlwaysOnSampler/, result[:sampler])
        refute result[:recording], 'the parent-based sampler must drop a span under an unsampled parent'
      end

      def test_config_file_without_a_tracer_provider_gets_none
        result = run_in_subprocess('OTEL_CONFIG_FILE' => write_config_file(<<~YAML)) do
          file_format: "1.0"
        YAML
          require 'dash0-opentelemetry'
          { tracer_provider_class: ::OpenTelemetry.tracer_provider.class.name }
        end

        refute result[:error], result[:error]
        refute_equal 'OpenTelemetry::SDK::Trace::TracerProvider', result[:tracer_provider_class]
      end

      private

      # Starts a span under a remote parent whose sampled flag is off, as an
      # incoming `traceparent` ending in `-00` would produce.
      def child_of_unsampled_parent
        parent = ::OpenTelemetry::Trace::SpanContext.new(
          trace_id: ['4bf92f3577b34da6a3ce929d0e0e4736'].pack('H*'),
          span_id: ['00f067aa0ba902b7'].pack('H*'),
          trace_flags: ::OpenTelemetry::Trace::TraceFlags::DEFAULT,
          remote: true
        )
        context = ::OpenTelemetry::Trace.context_with_span(::OpenTelemetry::Trace.non_recording_span(parent))
        tracer_provider = ::OpenTelemetry.tracer_provider
        span = tracer_provider.tracer('sampler-test').start_span('child', with_parent: context)
        result = {
          sampler: tracer_provider.sampler.description,
          recording: span.recording?,
          sampled: span.context.trace_flags.sampled?
        }
        span.finish
        result
      end
    end
  end
end

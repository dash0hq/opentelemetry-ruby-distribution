# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

lib = File.expand_path('lib', __dir__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
require 'dash0/opentelemetry/version'

Gem::Specification.new do |spec|
  spec.name        = 'dash0-opentelemetry'
  spec.version     = Dash0::OpenTelemetry::VERSION
  spec.authors     = ['Dash0 Inc.']
  spec.email       = ['support@dash0.com']

  spec.summary     = 'Dash0 OpenTelemetry distribution for Ruby'
  spec.description = 'An opinionated, zero-code OpenTelemetry distribution for Ruby that wraps ' \
                     'upstream OpenTelemetry and is designed to be injected by the Dash0 Kubernetes operator.'
  spec.homepage    = 'https://github.com/dash0hq/opentelemetry-ruby-distribution'
  spec.license     = 'Apache-2.0'

  # The native libraries are prebuilt (rake native:all) instead of declared as an
  # extension, so installing the gem needs no compiler. The gem works without
  # them, but doesn't publish the process context.
  spec.files = Dir.glob('lib/**/*.{rb,so}') +
               Dir.glob('ext/*') +
               Dir.glob('*.md') +
               ['LICENSE']

  spec.require_paths = ['lib']
  spec.required_ruby_version = '>= 3.3'

  # Upstream OpenTelemetry building blocks.
  spec.add_dependency 'opentelemetry-config', '~> 0.2.0'
  spec.add_dependency 'opentelemetry-exporter-otlp', '~> 0.37.0'
  spec.add_dependency 'opentelemetry-exporter-otlp-logs', '~> 0.7.0'
  spec.add_dependency 'opentelemetry-exporter-otlp-metrics', '~> 0.15.0'
  spec.add_dependency 'opentelemetry-instrumentation-all', '~> 0.103.0'
  spec.add_dependency 'opentelemetry-logs-sdk', '~> 0.8.1'
  spec.add_dependency 'opentelemetry-metrics-sdk', '~> 0.22.0'
  spec.add_dependency 'opentelemetry-propagator-xray', '~> 0.27.0'
  spec.add_dependency 'opentelemetry-resource-detector-container', '~> 0.4.0'
  spec.add_dependency 'opentelemetry-sdk', '~> 1.13.1'

  if spec.respond_to?(:metadata)
    spec.metadata['changelog_uri'] = 'https://github.com/dash0hq/opentelemetry-ruby-distribution/blob/main/CHANGELOG.md'
    spec.metadata['source_code_uri'] = 'https://github.com/dash0hq/opentelemetry-ruby-distribution'
    spec.metadata['bug_tracker_uri'] = 'https://github.com/dash0hq/opentelemetry-ruby-distribution/issues'
    spec.metadata['rubygems_mfa_required'] = 'true'
  end
end

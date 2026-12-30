# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'
require 'json'
require 'dash0/opentelemetry'
require_relative 'integration_helper'
require_relative '../support/process_context_message'

# Boots the distribution in a sample app and reads the published process context
# back from the app's memory.
class ProcessContextIntegrationTest < Minitest::Test
  include IntegrationHelper

  def setup
    context = Dash0::OpenTelemetry::ProcessContext
    skip 'the process context is Linux only' unless context.supported_platform?
    raise 'build the native library first: rake native:compile' unless File.file?(context.native_library)
  end

  def test_publishes_the_sdk_resource
    stages = run_app

    assert_equal stages['sdk']['resource'], resource(stages['boot'])
    assert_equal 'checkout', resource(stages['boot'])['service.name']
    assert_equal 2, context(stages['boot'])['version']
    assert_operator context(stages['boot'])['published_at'], :>, 0
  end

  def test_publishes_with_a_configuration_file
    file = File.join(REPO_ROOT, 'test', 'fixtures', 'otel-config.yaml')
    stages = run_app('OTEL_CONFIG_FILE' => file)

    assert_equal stages['sdk']['resource'], resource(stages['boot'])
  end

  def test_forked_processes_publish_their_own_context
    stages = run_app

    %w[child grandchild parent-after-fork daemon].each do |stage|
      assert_equal resource(stages['boot']), resource(stages[stage]), stage
    end
    assert_equal context(stages['boot'])['published_at'], context(stages['parent-after-fork'])['published_at']
    assert_operator context(stages['child'])['published_at'], :>, context(stages['boot'])['published_at']
  end

  def test_republishing_updates_the_same_mapping
    stages = run_app

    assert_equal({}, decoded(stages['boot'])[:attributes])
    %w[update child-after-update].each do |stage|
      assert_equal({ 'example.key' => 'value' }, decoded(stages[stage])[:attributes], stage)
      assert_equal resource(stages['boot']), resource(stages[stage]), stage
    end
    assert_operator context(stages['update'])['published_at'], :>, context(stages['boot'])['published_at']
  end

  def test_publishes_nothing_when_turned_off
    [{ 'DASH0_PROCESS_CONTEXT' => 'false' }, { 'OTEL_EXPERIMENTAL_PROCESS_CONTEXT_ENABLED' => 'false' },
     { 'OTEL_SDK_DISABLED' => 'true' }].each do |env|
      stdout, stderr, status = run_distro_app('process_context_off_app.rb', env: app_env.merge(env))

      assert_predicate status, :success?, stderr
      assert_includes stdout.lines, "MAPPINGS 0\n", env.inspect
    end
  end

  private

  def app_env
    {
      'DASH0_OTEL_COLLECTOR_BASE_URL' => 'http://127.0.0.1:9',
      'OTEL_SERVICE_NAME' => 'checkout',
      'OTEL_TRACES_EXPORTER' => 'none',
      'OTEL_METRICS_EXPORTER' => 'none',
      'OTEL_LOGS_EXPORTER' => 'none'
    }
  end

  def run_app(env = {})
    stdout, stderr, status = run_distro_app('process_context_app.rb', env: app_env.merge(env))

    assert_predicate status, :success?, stderr
    # The SDK also logs to stdout.
    reports = stdout.lines.grep(/\A{/).map { |line| JSON.parse(line) }
    reports.to_h { |report| [report['stage'], report] }
  end

  # The stage's only context. The specification allows one per process.
  def context(stage)
    assert_equal 1, stage['contexts'].size, stage['stage']
    stage['contexts'].first
  end

  def decoded(stage)
    ProcessContextMessage.decode([context(stage)['payload']].pack('H*'))
  end

  def resource(stage)
    decoded(stage)[:resource]
  end
end

# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'
require 'dash0/opentelemetry'

class ProcessContextTest < Minitest::Test
  include TestHelpers

  ProcessContext = Dash0::OpenTelemetry::ProcessContext
  UNSET = { 'DASH0_PROCESS_CONTEXT' => nil, 'OTEL_EXPERIMENTAL_PROCESS_CONTEXT_ENABLED' => nil }.freeze

  def test_enabled_by_default
    with_env(UNSET) { assert_predicate ProcessContext, :enabled? }
  end

  def test_either_variable_turns_it_off
    UNSET.each_key do |name|
      with_env(UNSET.merge(name => 'FALSE')) { refute_predicate ProcessContext, :enabled? }
    end
  end

  def test_native_library_depends_on_architecture_and_libc
    {
      %w[x86_64 linux] => 'x86_64-linux-gnu', %w[aarch64 linux-gnu] => 'aarch64-linux-gnu',
      %w[x86_64 linux-musl] => 'x86_64-linux-musl', %w[aarch64 linux-musl] => 'aarch64-linux-musl'
    }.each do |(cpu, os), directory|
      path = ProcessContext.native_library('host_cpu' => cpu, 'host_os' => os)

      assert_equal directory, File.basename(File.dirname(path))
    end
  end
end

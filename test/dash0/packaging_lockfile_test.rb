# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'
require 'bundler'
require 'dash0/opentelemetry/version'

module Dash0
  # packaging/Gemfile.lock resolves the gem from its own gemspec, so it records
  # the gem version and goes stale when VERSION is bumped without relocking.
  class PackagingLockfileTest < Minitest::Test
    LOCKFILE = File.expand_path('../../packaging/Gemfile.lock', __dir__)

    def test_lockfile_records_the_current_gem_version
      lockfile = Bundler::LockfileParser.new(File.read(LOCKFILE))
      locked = lockfile.specs.find { |spec| spec.name == 'dash0-opentelemetry' }

      assert_equal Dash0::OpenTelemetry::VERSION, locked&.version.to_s,
                   'packaging/Gemfile.lock is out of date; run `BUNDLE_GEMFILE=packaging/Gemfile bundle lock`'
    end
  end
end

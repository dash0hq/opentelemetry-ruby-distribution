# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

namespace :native do
  native_dir = 'lib/dash0/opentelemetry/process_context/native'

  desc 'Compile the native library for the running Ruby (Linux only)'
  task :compile do
    abort 'The native library only builds on Linux; use rake native:all' unless RUBY_PLATFORM.include?('linux')
    sh 'ext/build.sh', native_dir
  end

  desc 'Compile the native libraries for every supported platform (needs Docker)'
  task :all do
    %w[linux/amd64 linux/arm64].product(%w[ruby:3.3-bullseye ruby:3.3-alpine]).each do |platform, base|
      sh 'docker', 'build', '--quiet', '--platform', platform, '--build-arg', "BASE=#{base}",
         '--output', native_dir, 'ext'
    end
  end
end

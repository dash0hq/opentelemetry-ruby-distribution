# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

# Sample app for the process context integration test. Prints one JSON line per
# stage with the mappings a profiler would find in that process.

require 'json'
require_relative '../support/process_context_reader'

$stdout.sync = true

def report(stage)
  contexts = ProcessContextReader.read.map { |context| context.merge(payload: context[:payload].unpack1('H*')) }
  puts JSON.generate(stage: stage, pid: Process.pid, contexts: contexts)
end

publisher = Dash0::OpenTelemetry::ProcessContext

report('boot')
puts JSON.generate(stage: 'sdk', resource: OpenTelemetry.tracer_provider.resource.attribute_enumerator.to_h)

Process.wait(fork do
  report('child')
  Process.wait(fork { report('grandchild') })
end)
report('parent-after-fork')

publisher.publish(attributes: { 'example.key' => 'value' })
report('update')
Process.wait(fork { report('child-after-update') })

# Updates race with forks: every child must still find one complete context.
updater = Thread.new { 300.times { |i| publisher.publish(attributes: { 'example.key' => i.to_s * 50 }) } }
20.times do
  Process.wait(fork { exit!(ProcessContextReader.read.one? { |context| context[:published_at].positive? } ? 0 : 1) })
  abort 'a child forked during an update has no context' unless $?.success?
end
updater.join

# Process.daemon exits this process, so read the daemon's report through a pipe.
reader, writer = IO.pipe
Process.wait(fork do
  Process.daemon(true, true)
  $stdout.reopen(writer)
  report('daemon')
end)
writer.close
puts reader.read

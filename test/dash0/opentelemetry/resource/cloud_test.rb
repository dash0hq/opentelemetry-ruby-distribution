# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'
require 'fileutils'
require 'tmpdir'
require 'dash0/opentelemetry/resource/cloud'

module Dash0
  module OpenTelemetry
    module Resource
      class CloudTest < Minitest::Test
        include TestHelpers

        def test_kubernetes_by_variable
          Dir.mktmpdir do |root|
            assert Cloud.kubernetes?(root, { 'KUBERNETES_SERVICE_HOST' => '10.0.0.1' })
            refute Cloud.kubernetes?(root, { 'KUBERNETES_SERVICE_HOST' => ' ' })
          end
        end

        def test_kubernetes_by_hosts_file_header
          Dir.mktmpdir do |root|
            write(root, '/etc/hosts', "# Kubernetes-managed hosts file (host network).\n127.0.0.1 localhost\n")

            assert Cloud.kubernetes?(root, {})
          end
        end

        def test_not_kubernetes_with_another_hosts_file_or_none
          Dir.mktmpdir do |root|
            refute Cloud.kubernetes?(root, {})

            write(root, '/etc/hosts', "127.0.0.1 localhost\n# Kubernetes-managed hosts file\n")

            refute Cloud.kubernetes?(root, {})
          end
        end

        def test_present
          assert_nil Cloud.present(nil)
          assert_nil Cloud.present(" \n")
          assert_equal 'a b', Cloud.present(" a b\n")
        end

        def test_resource_attribute_keys_from_env_parses_as_the_sdk_does
          keys = with_env('OTEL_RESOURCE_ATTRIBUTES' => 'host.name=a, cloud.region=b,empty=,novalue,=x') do
            Cloud.resource_attribute_keys_from_env
          end

          assert_equal ['host.name', ' cloud.region', ''], keys
        end

        def test_resource_attribute_keys_from_env_without_the_variable
          with_env('OTEL_RESOURCE_ATTRIBUTES' => nil) do
            assert_empty Cloud.resource_attribute_keys_from_env
          end
        end

        private

        def write(root, path, content)
          file = File.join(root, path)
          FileUtils.mkdir_p(File.dirname(file))
          File.write(file, content)
        end
      end
    end
  end
end

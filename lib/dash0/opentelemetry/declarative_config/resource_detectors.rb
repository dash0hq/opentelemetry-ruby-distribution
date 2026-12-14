# frozen_string_literal: true

# SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
# SPDX-License-Identifier: Apache-2.0

module Dash0
  module OpenTelemetry
    module DeclarativeConfig
      # Lets a configuration file name the Dash0 resource detectors, e.g.
      #
      #   resource:
      #     detection/development:
      #       detectors:
      #         - dash0_distribution: {}
      #         - dash0_kubernetes: {}
      #         - dash0_service_name: {}
      #
      # opentelemetry-config has no extension point for detectors and warns about
      # names it does not know, so this patches its private resource builders.
      # The patch is skipped if those builders change.
      #
      # `dash0_aws` is the exception to naming: unless
      # DASH0_AWS_RESOURCE_DETECTION=false, it runs after every detector the file
      # names, whether the file names it or not, and an `aws` entry runs as
      # `dash0_aws` plus the upstream Lambda detector.
      module ResourceDetectors
        SERVICE_NAME_DETECTOR = 'dash0_service_name'
        DEFAULT_SERVICE_NAME = 'unknown_service'
        DETECTORS = {
          'dash0_distribution' => Resource::Distribution,
          'dash0_kubernetes' => Resource::KubernetesPod
        }.freeze
        UPSTREAM_AWS_DETECTOR = 'aws'
        # The upstream `aws` group's detectors that `dash0_aws` does not replace.
        UPSTREAM_AWS_KEPT = %i[lambda].freeze
        # Stands for UPSTREAM_AWS_KEPT in the detector list. Not a string, so no
        # file entry can name it.
        UPSTREAM_AWS_KEPT_ENTRY = :upstream_aws_kept
        PATCHED_METHODS = %i[run_detector build_resource detector_names_from build_detected_attributes].freeze

        # Prepended to the singleton class of OpenTelemetry::Config.
        module ConfigPatch
          private

          # The service name fallback runs in build_resource, after the file's
          # own attributes are known.
          def run_detector(name)
            return DETECTORS.fetch(name).detect if DETECTORS.key?(name)
            return ::OpenTelemetry::SDK::Resources::Resource.create({}) if name == SERVICE_NAME_DETECTOR
            return Resource::Aws.detect if name == Resource::Aws::NAME
            if name == UPSTREAM_AWS_KEPT_ENTRY
              return detect_resource('OpenTelemetry::Resource::Detector::AWS', UPSTREAM_AWS_KEPT)
            end

            super
          end

          def detector_names_from(detectors)
            ResourceDetectors.with_dash0_aws(super)
          end

          # Runs `dash0_aws` for a resource without a detection section.
          def build_detected_attributes(detection_cfg)
            return super if detection_cfg || !Resource::Aws.enabled?

            run_detector(Resource::Aws::NAME).attribute_enumerator.to_h
          end

          # Applies the service name fallback when the file names it and does not
          # set a service name of its own.
          def build_resource(resource_cfg)
            # Without a resource section, upstream runs no detectors at all.
            return super.merge(run_detector(Resource::Aws::NAME)) if resource_cfg.nil? && Resource::Aws.enabled?

            resource = super
            return resource unless ResourceDetectors.service_name_requested?(resource_cfg)

            service_name = resource.attribute_enumerator.to_h['service.name']
            return resource unless service_name.nil? || service_name == DEFAULT_SERVICE_NAME

            resource.merge(Resource::ServiceNameFallback.detect(declarative: true))
          end
        end

        module_function

        # Patches opentelemetry-config to run the Dash0 detectors. Safe to repeat.
        def install
          config = ::OpenTelemetry::Config.singleton_class
          unless PATCHED_METHODS.all? { |name| config.private_method_defined?(name) }
            Dash0::OpenTelemetry.log_error(
              'The installed opentelemetry-config is not supported by the Dash0 resource detectors. ' \
              'AWS resource detection is off, and configuration files cannot use dash0_aws, ' \
              'dash0_distribution, dash0_kubernetes, or dash0_service_name.'
            )
            return
          end

          config.prepend(ConfigPatch)
        end

        # Returns the detector names with `dash0_aws` last, once, while it is on.
        # While it is on, an `aws` entry becomes UPSTREAM_AWS_KEPT_ENTRY. While
        # it is off, a `dash0_aws` entry is dropped. Logs one line per changed
        # entry.
        #
        # @param names [Array<String>] the detector names in the file, in order
        # @return [Array<String, Symbol>]
        def with_dash0_aws(names)
          enabled = Resource::Aws.enabled?
          result = names.flat_map do |name|
            if name == Resource::Aws::NAME
              Dash0::OpenTelemetry.log_error(aws_disabled_but_named_message) unless enabled
              []
            elsif name == UPSTREAM_AWS_DETECTOR && enabled
              Dash0::OpenTelemetry.log_error(upstream_aws_replaced_message)
              [UPSTREAM_AWS_KEPT_ENTRY]
            else
              [name]
            end
          end
          enabled ? result + [Resource::Aws::NAME] : result
        end

        def upstream_aws_replaced_message
          "The configuration file names the upstream #{UPSTREAM_AWS_DETECTOR} resource detector; " \
            "using #{Resource::Aws::NAME} in place of its EC2, ECS and EKS detectors. " \
            "Set #{Resource::Aws::OPT_OUT_ENV}=false to keep them."
        end

        def aws_disabled_but_named_message
          "The configuration file names #{Resource::Aws::NAME}, but #{Resource::Aws::OPT_OUT_ENV}=false turns it off."
        end

        # Whether the file names the service name fallback detector.
        def service_name_requested?(resource_cfg)
          Array(resource_cfg&.detection_development&.detectors).any? do |detector|
            detector&.additional_properties&.key?(SERVICE_NAME_DETECTOR)
          end
        end
      end
    end
  end
end

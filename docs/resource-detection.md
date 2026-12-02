# Resource detection

The distribution builds the OpenTelemetry resource from several detectors applied in order.
Later detectors take precedence on attribute key conflicts, except for the distribution identity attributes, which are always applied last.

With a [declarative configuration file](configuration#declarative-configuration), the file defines the resource instead, and the detectors below apply only when the file names them.

## Upstream detectors

The SDK adds process and SDK attributes automatically.
The upstream `container` detector (`opentelemetry-resource-detector-container`) adds `container.id` by reading the container's cgroup file.

## Dash0 detectors

In a configuration file, these detectors are named `dash0_distribution`, `dash0_kubernetes`, and `dash0_service_name`.

### Distribution identity

The `Distribution` detector always adds:

| Attribute | Value |
| --- | --- |
| `telemetry.distro.name` | `dash0-ruby` |
| `telemetry.distro.version` | The installed gem version |

### Kubernetes pod UID

The `KubernetesPod` detector adds `k8s.pod.uid` when the process is running inside a Kubernetes pod.

It first checks `/etc/hosts` for the `# Kubernetes-managed hosts file` marker to confirm a pod context.
If the marker is present, it reads the pod UID from cgroup files:

- **cgroup v1:** parses `/proc/self/mountinfo` for a mount path containing `/pods/<uid>`.
- **cgroup v2:** parses `/proc/self/cgroup` for the penultimate segment of each cgroup line, which encodes the pod UID in slice notation (e.g. `kubepods-pod<uid>.slice`, with underscores normalized to dashes).

If neither file yields a UID, the detector adds no attribute and fails silently.

### Service name fallback

The `ServiceNameFallback` detector provides a `service.name` when none has been configured.
It checks, in order:

1. The top-level `module <Name>` declaration in `config/application.rb` or `config/app.rb` (Rails, Hanami).
2. An inline application class or a `run <AppClass>` target in `config.ru` (modular Sinatra, Roda, plain Rack, single-file Rails).
3. The entry script name (`$PROGRAM_NAME`), when it is not a known wrapper.

Known wrappers (`bundle`, `puma`, `rackup`, `rails`, `sidekiq`, and others) are deliberately skipped rather than used as a service name.
When none of these sources yields a useful name, the detector adds no attribute and the SDK's `unknown_service` default stands.

The fallback is skipped entirely when `OTEL_SERVICE_NAME` is set, when `service.name` appears in `OTEL_RESOURCE_ATTRIBUTES`, or when `DASH0_AUTOMATIC_SERVICE_NAME=false`.

With a configuration file, the fallback applies only when the file sets no `service.name`, or sets it to `unknown_service`.
It then uses `OTEL_SERVICE_NAME` if set, and ignores `OTEL_RESOURCE_ATTRIBUTES`.

## How the service name is chosen

Without a configuration file, the first of these that is set gives the `service.name`:

1. `OTEL_SERVICE_NAME`.
2. `service.name` in `OTEL_RESOURCE_ATTRIBUTES`.
3. The [service name fallback](#service-name-fallback).

With a configuration file that reads `OTEL_RESOURCE_ATTRIBUTES` through `attributes_list`, the first two swap places.
Attributes set in the file take precedence over every detector, including `dash0_service_name`, which reads `OTEL_SERVICE_NAME`.

## Detectors in a configuration file

A configuration file can name these detectors:

| Detector | Attributes |
| --- | --- |
| `container` | `container.id` |
| `dash0_distribution` | `telemetry.distro.name` and `telemetry.distro.version` |
| `dash0_kubernetes` | `k8s.pod.uid`, when running in Kubernetes |
| `dash0_service_name` | The service name described under [Service name fallback](#service-name-fallback) |
| `aws`, `azure`, `google_cloud_platform` | `cloud.*` attributes |

The Ruby SDK has no `host`, `os`, `process` or `service` detectors.
Any other name is skipped with an `unknown resource detector` message, and the SDK starts anyway.
The process and SDK attributes are added in either mode.

A file that names `container`, `dash0_distribution`, `dash0_service_name` and `dash0_kubernetes` reports the same attributes as the distribution without a configuration file:

| Attributes | Reported |
| --- | --- |
| `process.*` | `process.pid`, `process.command` and `process.runtime.*` |
| `container.id` | yes |
| `k8s.pod.uid` | yes, in Kubernetes |
| `host.*`, `os.*`, `service.instance.id`, `cloud.*` | no |

## Your own attributes

Add attributes with `OTEL_RESOURCE_ATTRIBUTES`, as comma-separated `key=value` pairs.
A configuration file reads it only through `attributes_list`:

```yaml
resource:
  attributes_list: ${OTEL_RESOURCE_ATTRIBUTES:-}
```

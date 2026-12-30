# Configuration

The distribution is configured through environment variables, or through a [declarative configuration file](#declarative-configuration).
`DASH0_*` variables control distribution-specific behavior; standard `OTEL_*` variables control the OpenTelemetry SDK and exporters.

## Dash0 variables

| Variable | Description |
| --- | --- |
| `DASH0_OTEL_COLLECTOR_BASE_URL` | **Required** unless a [configuration file](#declarative-configuration) is used. Base URL of the OpenTelemetry collector. Each signal is exported to `<base>/v1/{traces,metrics,logs}`. If neither is set, the distribution stands down and exports nothing. |
| `DASH0_DISABLE` | Set to `true` to disable the distribution entirely. |
| `DASH0_AUTOMATIC_SERVICE_NAME` | Set to `false` to opt out of the automatic `service.name` fallback (see below). |
| `DASH0_AWS_RESOURCE_DETECTION` | Set to `false` to turn off [AWS resource detection](#aws-resource-detection), which is on by default. |
| `DASH0_GCP_RESOURCE_DETECTION` | Set to `false` to turn off [GCP resource detection](#gcp-resource-detection), which is on by default. |
| `DASH0_PROCESS_CONTEXT` | Set to `false` to stop publishing the [process context](#process-context), which is on by default on Linux. |
| `DASH0_BOOTSTRAP_SPAN` | If set to a non-empty string, a span with that name is emitted once at startup. Useful for confirming the distribution is active. |
| `DASH0_FLUSH_ON_SIGTERM_SIGINT` | Set to `true` to install SIGTERM/SIGINT handlers that flush pending telemetry before re-raising the signal. Do not use if the application already installs handlers for these signals. |
| `DASH0_FLUSH_ON_EXIT` | Telemetry is flushed on process exit by default (via an `at_exit` hook). Set to `false` to disable. |
| `DASH0_DEBUG` | Set to `true` for additional debug logging on stderr. |
| `DASH0_DEBUG_PRINT_SPANS` | Set to `true` to print every span to stdout via a console exporter alongside the normal OTLP export. |

## OpenTelemetry variables

Standard OpenTelemetry environment variables are honored because the distribution uses the upstream SDK and exporters.
Commonly useful ones:

| Variable | Description |
| --- | --- |
| `OTEL_CONFIG_FILE` | Path to a [declarative configuration file](#declarative-configuration). When set, the file configures the SDK instead of environment variables. When unset, the distribution uses `/etc/opentelemetry/ruby/otel-config.yaml` if it exists. |
| `OTEL_SERVICE_NAME` | Sets `service.name` explicitly. Also disables the automatic service name fallback. |
| `OTEL_RESOURCE_ATTRIBUTES` | Additional resource attributes as `key=value` pairs. A `service.name` here also disables the automatic fallback. |
| `OTEL_RUBY_ENABLED_INSTRUMENTATIONS` | Comma-separated allowlist of instrumentations to enable (by snake_case name, e.g. `net_http,rack`). When unset, all supported instrumentations are enabled. |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | Overrides the OTLP endpoint. Defaults to `DASH0_OTEL_COLLECTOR_BASE_URL`; set explicitly only to override. |
| `OTEL_EXPORTER_OTLP_PROTOCOL` | OTLP protocol. Defaults to `http/protobuf` (the only protocol the Ruby SDK's default path supports). |
| `OTEL_EXPORTER_OTLP_HEADERS` | Extra headers for the OTLP exporter, e.g. an authorization token for direct Dash0 ingress. |
| `OTEL_PROPAGATORS` | Context propagators. Defaults to `tracecontext,baggage,xray`: incoming `traceparent`, `baggage`, and AWS X-Ray `X-Amzn-Trace-Id` headers are all read, the X-Ray context wins when both carry a parent, and all three headers are written on outgoing requests. An `X-Amzn-Trace-Id` without a `Parent`, as an AWS load balancer adds, is ignored. Set explicitly to override, e.g. `tracecontext,baggage` to drop X-Ray. |
| `OTEL_TRACES_SAMPLER` | Trace sampler. Defaults to `always_on`: every span is recorded, even when an incoming `traceparent` has its sampled flag off, so a sampling caller such as a load balancer or an API gateway does not decide what this service records. Set explicitly to override, e.g. `parentbased_always_on` to follow the caller's sampling decision. |
| `OTEL_METRIC_EXPORT_INTERVAL` | Periodic metric reader interval, in milliseconds. |
| `OTEL_METRIC_EXPORT_TIMEOUT` | Periodic metric reader timeout, in milliseconds. |

Standard batch-processor variables (`OTEL_BSP_*` for traces, `OTEL_BLRP_*` for logs) and `OTEL_SDK_DISABLED` are honored by the underlying SDK as well.

## Automatic service name

When no service name is configured, the distribution derives one from the application's own identity.
It checks, in order of preference:

1. The top-level `module <Name>` declaration in `config/application.rb` or `config/app.rb` (Rails, Hanami) — e.g. `module DemoApp` becomes `demo_app`.
2. An inline application class or a `run <AppClass>` target in `config.ru` (modular Sinatra, Roda, plain Rack, single-file Rails).
3. The entry script name (`$PROGRAM_NAME`), when it is not a known wrapper or launcher.

Known wrappers (`bundle`, `puma`, `rackup`, `rails`, `sidekiq`, and others) are deliberately skipped rather than used as a service name.
When none of these sources yields a useful name, the distribution leaves `service.name` unset and the SDK's `unknown_service` default stands.

The fallback is skipped entirely when `OTEL_SERVICE_NAME` is set, when `service.name` appears in `OTEL_RESOURCE_ATTRIBUTES`, or when `DASH0_AUTOMATIC_SERVICE_NAME=false`.

## AWS resource detection

On AWS, the distribution adds resource attributes that describe where the application runs: `cloud.provider`, `cloud.platform`, `cloud.region`, `cloud.availability_zone` and `cloud.account.id`, and more depending on the platform.
This is on by default, with or without a configuration file.
See [Resource detection](resource-detection#aws) for the attributes on each platform.

- On EC2, it reads the DMI files in `/sys/class/dmi/id` and `/run/cloud-init/instance-data.json`, and asks the instance metadata service (IMDSv2) only for what those files lack.
  It sets `host.id` to the instance ID and `host.name` to its hostname, along with `host.type`, `host.image.id` and `cloud.resource_id`.
  With `AWS_EC2_METADATA_DISABLED=true`, it does not call IMDS.
- On ECS, it calls the task metadata endpoint and sets the `aws.ecs.*` and `container.*` attributes, `cloud.resource_id` (the container ARN), `aws.ecs.service.name` for a task that a service launched, and the `aws.log.*` attributes for a container that uses the `awslogs` log driver.
- On Lambda, and on Kubernetes including EKS, it adds nothing.
  On EKS, the Dash0 operator sets these attributes.
- Anywhere else, it adds nothing and makes no network call.

The metadata calls happen during startup, without retries, and give up after one second.

Attributes set with `OTEL_RESOURCE_ATTRIBUTES`, or in a configuration file, take precedence.
A configuration file that names the upstream `aws` resource detector gets the distribution's detector in place of the upstream EC2, ECS and EKS detectors, keeps the upstream Lambda detector, and logs a line saying so.
The upstream detectors come from the `opentelemetry-resource-detector-aws` gem, which the distribution does not bundle.

Set `DASH0_AWS_RESOURCE_DETECTION=false` to turn this off.
An `aws` entry in a configuration file then runs the upstream detectors as named.
The variable also wins over a configuration file that names the `dash0_aws` detector: the distribution drops that entry and logs a warning.

## GCP resource detection

On GCP, the distribution adds resource attributes that describe where the application runs: `cloud.provider`, `cloud.platform`, `cloud.region`, `cloud.account.id` and `cloud.resource_id`, and more depending on the platform.
This is on by default, with or without a configuration file.
See [Resource detection](resource-detection#gcp) for the attributes on each platform.

- On Compute Engine, including in a container on a VM, it sets `cloud.availability_zone` and the `host.*` and `gcp.gce.*` attributes of the VM.
- On Cloud Run services, functions and jobs, it sets the `faas.*` attributes, and on jobs the `gcp.cloud_run.job.*` attributes.
- On Kubernetes including GKE, on Cloud Functions (1st gen), on App Engine, and on Cloud Run worker pools and instances, it adds nothing.
  On GKE, the Dash0 operator sets these attributes.
- Anywhere else, it adds nothing and makes no network call.

On Compute Engine and Cloud Run, it calls the metadata server at `169.254.169.254`, or at `GCE_METADATA_HOST` if that is set.
The calls happen during startup, all at once, without retries, and give up after one second.

Attributes set with `OTEL_RESOURCE_ATTRIBUTES`, or in a configuration file, take precedence.
A configuration file that names the upstream `google_cloud_platform` resource detector gets the distribution's detector in its place, and logs a line saying so.
On Cloud Functions (1st gen), App Engine, Cloud Run worker pools and Cloud Run instances, the upstream detector runs as named.
It comes from the `opentelemetry-resource-detector-google_cloud_platform` gem, which the distribution does not bundle.

Set `DASH0_GCP_RESOURCE_DETECTION=false` to turn this off.
A `google_cloud_platform` entry in a configuration file then runs the upstream detector as named.
The variable also wins over a configuration file that names the `dash0_gcp` detector: the distribution drops that entry and logs a warning.

## Process context

On Linux, the distribution publishes the SDK's resource attributes in the memory of the process, in the format of the [OpenTelemetry process context](https://github.com/open-telemetry/opentelemetry-specification/blob/main/oteps/profiles/4719-process-ctx.md).
An eBPF profiler on the same host reads them, so profiles carry the same `service.name` and other resource attributes as traces, metrics, and logs.
Reading them requires permission to read the memory of the process.

Forked processes, such as Puma or Unicorn workers, publish their own copy.
The distribution ships a small native library for glibc and musl on x86-64 and arm64.
On any other platform, or if publishing fails, everything else works as usual; set `DASH0_DEBUG=true` to log the reason.

Set `DASH0_PROCESS_CONTEXT=false` to turn this off.
`OTEL_EXPERIMENTAL_PROCESS_CONTEXT_ENABLED=false` does the same.

## Declarative configuration

Instead of environment variables, the OpenTelemetry SDK can be configured with an OpenTelemetry [declarative configuration file](https://opentelemetry.io/docs/languages/sdk-configuration/declarative-configuration/) by setting `OTEL_CONFIG_FILE` to its path.
When `OTEL_CONFIG_FILE` is unset or empty, the distribution uses `/etc/opentelemetry/ruby/otel-config.yaml` if that file exists, and otherwise configures the SDK from environment variables.
When `OTEL_CONFIG_FILE` is set, the distribution uses that path even if the file does not exist; the error is logged and the distribution stands down.
The file is then the complete SDK configuration: it defines the resource, propagators, processors, readers, and exporters.
As the specification requires, other `OTEL_*` environment variables are ignored unless the file references them with `${VARIABLE}` substitution.

When a configuration file is used, `DASH0_OTEL_COLLECTOR_BASE_URL` sets the default for `OTEL_EXPORTER_OTLP_ENDPOINT`, without a trailing slash, so a file that references `${OTEL_EXPORTER_OTLP_ENDPOINT}` exports to the collector.
An explicitly set `OTEL_EXPORTER_OTLP_ENDPOINT` takes precedence.

A file that exports all three signals to a collector looks like this:

```yaml
file_format: "1.0"
resource:
  attributes:
    - name: service.name
      value: ${OTEL_SERVICE_NAME:-unknown_service}
  detection/development:
    detectors:
      - container: {}
      - dash0_distribution: {}
      - dash0_kubernetes: {}
      - dash0_service_name: {}
propagator:
  composite:
    - tracecontext: {}
    - baggage: {}
tracer_provider:
  processors:
    - batch:
        exporter:
          otlp_http:
            endpoint: ${OTEL_EXPORTER_OTLP_ENDPOINT:-http://localhost:4318}/v1/traces
meter_provider:
  readers:
    - periodic:
        exporter:
          otlp_http:
            endpoint: ${OTEL_EXPORTER_OTLP_ENDPOINT:-http://localhost:4318}/v1/metrics
logger_provider:
  processors:
    - batch:
        exporter:
          otlp_http:
            endpoint: ${OTEL_EXPORTER_OTLP_ENDPOINT:-http://localhost:4318}/v1/logs
```

A reference is written as `${NAME}`, `${env:NAME}`, or `${NAME:-default}`, where the default applies when the variable is unset or empty.
Use `$$` for a literal `$`.
Write a component without settings as `{}`, e.g. `batch: {}`; some components, such as processors, are ignored when written with no value at all.
Without a `propagator` section, trace context is not propagated.
The `tracecontext,baggage,xray` default does not apply; list `xray` in the file to propagate AWS X-Ray headers.
When the file has a `tracer_provider` section without a `sampler`, the distribution sets the sampler to `always_on`, as it does under environment configuration.
To follow the caller's sampling decision instead, declare a sampler in the file, e.g. `parent_based: { root: { always_on: {} } }` under `tracer_provider.sampler`.

These distribution settings still apply with a configuration file: `DASH0_DISABLE`, `DASH0_AUTOMATIC_SERVICE_NAME`, `DASH0_AWS_RESOURCE_DETECTION`, `DASH0_GCP_RESOURCE_DETECTION`, `DASH0_PROCESS_CONTEXT`, `DASH0_BOOTSTRAP_SPAN`, `DASH0_FLUSH_ON_SIGTERM_SIGINT`, `DASH0_FLUSH_ON_EXIT`, `DASH0_DEBUG`, and `OTEL_RUBY_ENABLED_INSTRUMENTATIONS`.
`DASH0_DEBUG_PRINT_SPANS` does not apply; add a `console: {}` exporter to the file instead.

If the file cannot be loaded, the distribution logs an error and the application keeps running without telemetry.
If the file sets `disabled: true`, the distribution installs nothing.

### Resource detectors

A configuration file can name these resource detectors under `resource.detection/development.detectors`:

| Detector | Description |
| --- | --- |
| `container` | Adds `container.id`. |
| `dash0_aws` | Adds the [AWS](resource-detection#aws) attributes. Runs after every other detector without being named, unless `DASH0_AWS_RESOURCE_DETECTION=false` is set. |
| `dash0_gcp` | Adds the [GCP](resource-detection#gcp) attributes. Runs after every other detector, including `dash0_aws`, without being named, unless `DASH0_GCP_RESOURCE_DETECTION=false` is set. |
| `dash0_distribution` | Adds `telemetry.distro.name` and `telemetry.distro.version`. |
| `dash0_kubernetes` | Adds `k8s.pod.uid`. |
| `dash0_service_name` | Applies the [automatic service name](#automatic-service-name) when the file sets no `service.name`, or sets it to `unknown_service`. Uses `OTEL_SERVICE_NAME` if it is set. |

Attributes the file sets explicitly take precedence over detected ones.
The `included` and `excluded` attribute filters under `detection/development` apply to `dash0_aws` and `dash0_gcp` too.
An `aws` entry runs as `dash0_aws` plus the upstream Lambda detector, unless `DASH0_AWS_RESOURCE_DETECTION=false` is set.
A `google_cloud_platform` entry runs as `dash0_gcp`, unless `DASH0_GCP_RESOURCE_DETECTION=false` is set or the application runs on Cloud Functions (1st gen), App Engine, a Cloud Run worker pool or a Cloud Run instance.
Other detector names, including `host`, `process`, and `service`, are skipped with a warning.
Process attributes are always included.

### Unsupported settings

Some settings in the configuration schema are not supported by the Ruby SDK yet.
The distribution logs a warning and skips them.
These include `pull` metric readers, `otlp_grpc` and `otlp_file/development` exporters, `temporality_preference`, `default_histogram_aggregation`, and view `stream.attribute_keys`, `stream.name`, and `stream.description`.

## Advanced: DISALLOWED_LIB_PATH

`DISALLOWED_LIB_PATH` accepts a comma-separated list of gem name prefixes that the distribution should not add to the load path when injected.
Its primary use is to resolve a `google-protobuf` version conflict: when the application uses a different version of `google-protobuf` at runtime, set `DISALLOWED_LIB_PATH=google-protobuf` to let the application's copy take precedence.
If the application's version is incompatible with the OTLP exporter, the distribution stands down rather than crash.

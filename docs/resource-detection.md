# Resource detection

The distribution builds the OpenTelemetry resource from several detectors applied in order.
Later detectors take precedence on attribute key conflicts, except for the distribution identity attributes, which are always applied last.

With a [declarative configuration file](configuration#declarative-configuration), the file defines the resource instead, and the detectors below apply only when the file names them.
The AWS and GCP detectors are the exception: they run in both modes unless `DASH0_AWS_RESOURCE_DETECTION=false` or `DASH0_GCP_RESOURCE_DETECTION=false` is set.

## Upstream detectors

The SDK adds process and SDK attributes automatically.
The upstream `container` detector (`opentelemetry-resource-detector-container`) adds `container.id` by reading the container's cgroup file.

## Dash0 detectors

In a configuration file, these detectors are named `dash0_aws`, `dash0_gcp`, `dash0_distribution`, `dash0_kubernetes`, and `dash0_service_name`.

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

### AWS

The `dash0_aws` detector runs after the container, Kubernetes pod UID and service name fallback detectors.
It decides where it runs from local files and environment variables only, and checks in this order:

1. **Kubernetes**: `/etc/hosts` starts with the kubelet's `# Kubernetes-managed hosts file` header, or `KUBERNETES_SERVICE_HOST` is set.
   The detector adds nothing, because the Dash0 operator sets the AWS attributes on EKS.
2. **Lambda**: `AWS_LAMBDA_FUNCTION_NAME` is set.
   The detector adds nothing.
3. **ECS**: `ECS_CONTAINER_METADATA_URI_V4` is set.
   The detector calls the task metadata endpoint.
4. **EC2**: the DMI file `/sys/class/dmi/id/sys_vendor` is `Amazon EC2`, or, on older Xen instance types, `Xen` with a `bios_version` ending in `.amazon` or a `/sys/hypervisor/uuid` starting with `ec2`.
   The detector reads the DMI files and `/run/cloud-init/instance-data.json`, and asks IMDSv2 only for what those files lack.

Anywhere else, the detector adds nothing and makes no network call.
The metadata calls happen during startup, without retries, and each lookup gives up after one second.

| Attribute | EC2 | ECS |
| --- | --- | --- |
| `cloud.provider` | `aws` | `aws` |
| `cloud.platform` | `aws_ec2` | `aws_ecs` |
| `cloud.region`, `cloud.availability_zone`, `cloud.account.id` | yes | yes |
| `cloud.resource_id` | The instance ARN | The container ARN |
| `host.id`, `host.type` | The instance ID and type | The container instance's, on ECS on EC2 only |
| `host.image.id` | yes | no |
| `host.name` | The instance's hostname, also in a container | no |
| `aws.ecs.cluster.arn`, `aws.ecs.container.arn`, `aws.ecs.launchtype`, `aws.ecs.task.arn`, `aws.ecs.task.family`, `aws.ecs.task.id`, `aws.ecs.task.revision` | no | yes |
| `aws.ecs.service.name` | no | For a task that a service launched |
| `container.id`, `container.name`, `container.image.id`, `container.image.name`, `container.image.tags` | no | yes |
| `aws.log.group.names`, `aws.log.group.arns`, `aws.log.stream.names`, `aws.log.stream.arns` | no | With the `awslogs` log driver |

In a container on EC2, `/run/cloud-init` is usually not visible, so the region, availability zone, account and hostname come from IMDS.
If IMDS does not answer, for example from a bridge-mode container at a hop limit of 1, only the attributes from the DMI files are set.
With `AWS_EC2_METADATA_DISABLED=true`, the detector does not call IMDS.

On ECS, the detector's `container.id` replaces the one from the `container` detector.
Attributes set with `OTEL_RESOURCE_ATTRIBUTES`, or in a configuration file, take precedence over the detector.
Set `DASH0_AWS_RESOURCE_DETECTION=false` to turn it off, even when a configuration file names `dash0_aws`.

### GCP

The `dash0_gcp` detector runs after the AWS detector.
It decides where it runs from local files and environment variables only, and checks in this order:

1. **Kubernetes**: `/etc/hosts` starts with the kubelet's `# Kubernetes-managed hosts file` header, or `KUBERNETES_SERVICE_HOST` is set.
   The detector adds nothing, because the Dash0 operator sets the GCP attributes on GKE.
2. **Cloud Functions (1st gen), App Engine, Cloud Run worker pools and instances**: `FUNCTION_TARGET` is set without `K_CONFIGURATION`, or `GAE_SERVICE`, `CLOUD_RUN_WORKER_POOL` or `CLOUD_RUN_INSTANCE` is set.
   The detector adds nothing.
3. **Cloud Run job**: `CLOUD_RUN_JOB` is set.
4. **Cloud Run service**: `K_SERVICE` and `K_CONFIGURATION` are set.
   This includes Cloud Run functions.
5. **Compute Engine**: the DMI file `/sys/class/dmi/id/product_name` starts with `Google`.

Anywhere else, the detector adds nothing and makes no network call.
On Cloud Run and Compute Engine, the detector asks the metadata server for the project ID and the rest, at `169.254.169.254` or at `GCE_METADATA_HOST` if it is set.
The metadata calls happen during startup, all at once, without retries, and give up after one second together.

| Attribute | Compute Engine | Cloud Run service | Cloud Run job |
| --- | --- | --- | --- |
| `cloud.provider` | `gcp` | `gcp` | `gcp` |
| `cloud.platform` | `gcp_compute_engine` | `gcp_cloud_run` | `gcp_cloud_run` |
| `cloud.account.id` | The project ID | The project ID | The project ID |
| `cloud.region` | yes | yes | yes |
| `cloud.availability_zone` | yes | no | no |
| `cloud.resource_id` | The instance's full resource name | The service's full resource name | The job's full resource name |
| `host.id`, `host.name`, `host.type`, `host.image.name` | The instance ID, name, machine type and image name | no | no |
| `gcp.gce.instance.name`, `gcp.gce.instance.hostname` | yes | no | no |
| `gcp.gce.instance_group_manager.name` and `.zone` or `.region` | In a managed instance group | no | no |
| `faas.name` | no | `K_SERVICE` | `CLOUD_RUN_JOB` |
| `faas.version` | no | `K_REVISION` | no |
| `faas.instance` | no | The instance ID | The instance ID |
| `gcp.cloud_run.job.execution`, `gcp.cloud_run.job.task_index` | no | no | yes |

In a container on Compute Engine, the attributes describe the VM.
If the metadata server does not answer, only the attributes from the environment are set.
Attributes set with `OTEL_RESOURCE_ATTRIBUTES`, or in a configuration file, take precedence over the detector.
Set `DASH0_GCP_RESOURCE_DETECTION=false` to turn it off, even when a configuration file names `dash0_gcp`.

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
| `dash0_aws` | The [AWS](#aws) attributes. Runs last without being named, unless `DASH0_AWS_RESOURCE_DETECTION=false` is set. |
| `dash0_gcp` | The [GCP](#gcp) attributes. Runs last, after `dash0_aws`, without being named, unless `DASH0_GCP_RESOURCE_DETECTION=false` is set. |
| `dash0_distribution` | `telemetry.distro.name` and `telemetry.distro.version` |
| `dash0_kubernetes` | `k8s.pod.uid`, when running in Kubernetes |
| `dash0_service_name` | The service name described under [Service name fallback](#service-name-fallback) |
| `aws` | Runs as `dash0_aws` plus the upstream Lambda detector, with a log line, unless `DASH0_AWS_RESOURCE_DETECTION=false` is set |
| `google_cloud_platform` | Runs as `dash0_gcp`, with a log line, unless `DASH0_GCP_RESOURCE_DETECTION=false` is set. On Cloud Functions (1st gen), App Engine, Cloud Run worker pools and Cloud Run instances it runs the upstream detector, from the `opentelemetry-resource-detector-google_cloud_platform` gem, which the distribution does not bundle |
| `azure` | `cloud.*` attributes |

The Ruby SDK has no `host`, `os`, `process` or `service` detectors.
Any other name is skipped with an `unknown resource detector` message, and the SDK starts anyway.
The process and SDK attributes are added in either mode.

A file that names `container`, `dash0_distribution`, `dash0_service_name` and `dash0_kubernetes` reports the same attributes as the distribution without a configuration file:

| Attributes | Reported |
| --- | --- |
| `process.*` | `process.pid`, `process.command` and `process.runtime.*` |
| `container.id` | yes |
| `k8s.pod.uid` | yes, in Kubernetes |
| `cloud.*`, `aws.*`, and `host.*` on EC2 | yes, on AWS, from `dash0_aws` |
| `cloud.*`, `faas.*`, `gcp.*`, and `host.*` on Compute Engine | yes, on GCP, from `dash0_gcp` |
| `os.*`, `service.instance.id` | no |

## Your own attributes

Add attributes with `OTEL_RESOURCE_ATTRIBUTES`, as comma-separated `key=value` pairs.
A configuration file reads it only through `attributes_list`:

```yaml
resource:
  attributes_list: ${OTEL_RESOURCE_ATTRIBUTES:-}
```

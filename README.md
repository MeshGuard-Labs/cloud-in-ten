# cloud-in-ten

Put a jar on EC2 behind an Application Load Balancer in one command, with no console clicking.

```bash
cp terraform/terraform.tfvars.example terraform/terraform.tfvars   # set github_repo, optionally jar_path
make ec2-up                                            # package, upload, apply
make ec2-url
make ec2-destroy
```

`ec2-up` packages a Maven project, hands the jar to Terraform, and Terraform uploads it to S3 before the instance exists. One apply, about five minutes, most of it the load balancer.

What it creates: a VPC, two public subnets across two availability zones, an internet gateway, an Application Load Balancer, a `t3.micro` Auto Scaling group running the jar under systemd, an S3 bucket holding the artifact, the instance role, the GitHub Actions role (OIDC, no stored keys), and two CloudWatch alarms.

## What it looks like

No local server and no SSH. The load balancer's DNS name answers on its own, and the hostname in the body is the instance the group started:

![The ALB DNS name answering with the instance hostname](docs/homepage.png)

Every request is one line in CloudWatch, under `/cloud-in-ten-ec2/app`, one stream per instance:

![A request line in CloudWatch Logs](docs/cloudwatch-logs.png)

Both alarms from `monitoring.tf`, quiet after the first boot:

![The two alarms in OK state](docs/cloudwatch-alarms.png)

## Layout

```
.
├── Makefile                     # every entry point, nothing hidden behind a script
├── terraform/
│   ├── versions.tf              # providers, default tags
│   ├── variables.tf             # 11 inputs, most with defaults
│   ├── network.tf               # VPC, subnets, IGW, routes, security groups
│   ├── ec2.tf                   # AMI, artifact bucket, IAM, launch template, ASG
│   ├── app.tf                   # ALB, target group, listener
│   ├── iam-oidc.tf              # GitHub Actions deploy role, no stored keys
│   ├── monitoring.tf            # log group, SNS topic, unhealthy-host and 5xx alarms
│   ├── templates/user-data.sh.tftpl
│   ├── outputs.tf               # url, asg name, bucket, role arn
│   └── terraform.tfvars.example
├── docs/                        # screenshots used by this README
└── .github/workflows/ci.yml     # fmt, validate, tflint on pull requests
```

Application code does not live here. This repository owns infrastructure only: the jar is built from the application repository and uploaded by Terraform.

The state file stays in `terraform/` and is ignored by git.

## How a deploy works

```mermaid
graph TD
    A[VPC / subnets / security groups] --> B[S3 bucket<br/>cloud-in-ten-ec2-artifacts-ACCOUNT]
    B --> C[releases/SHA/app.jar]
    B --> D[app/current.jar]
    C --> E[launch template<br/>user_data carries the sha]
    D --> E
    E --> F[Auto Scaling group<br/>desired 1, min_healthy 100%]
    A --> G[ALB + target group + listener]
    G --> F
    F --> H[instance boots: install JRE, s3 cp, systemd start]
    H --> I[ALB health check passes]
    I --> J[url answers]
```

The object comes before the launch template, and the launch template before the group, because the instance downloads the jar at boot. Letting Terraform own the object is what makes this a single apply instead of "create the bucket, copy the jar, apply again".

GitHub Actions can do the same upload later — see [Deploying from GitHub Actions](#deploying-from-github-actions) for the OIDC role and the instance refresh.

## Deploying from GitHub Actions

The workflow in the application repository does the same upload the Makefile does, without a laptop involved:

```
push a v* tag (or run the workflow by hand)
   └─ mvn package
        └─ OIDC → assume the deploy role (no stored access key)
             └─ s3 cp jar → s3://<project>-artifacts-<account>/releases/<sha>/app.jar
                          and → s3://.../app/current.jar
                  └─ aws autoscaling start-instance-refresh
                       └─ ASG launches a new instance
                            └─ user_data: install JRE, s3 cp current.jar, systemd start
                                 └─ ALB health check passes → old instance terminated
```

Repository **variables** (Settings → Secrets and variables → Actions → Variables), each one straight from `terraform output`:

| Variable | Value from |
|---|---|
| `AWS_ROLE_ARN` | `deploy_role_arn` |
| `AWS_REGION` | `region` |
| `ARTIFACT_BUCKET` | `artifact_bucket` |
| `ARTIFACT_KEY` | `artifact_key` (`app/current.jar`) |
| `ASG_NAME` | `asg_name` |
| `APP_URL` | `url` (optional, enables the smoke test) |

None of these are secrets, so they belong in Variables rather than Secrets. The OIDC trust policy is scoped to `repo:<github_repo>:ref:refs/heads/main` and to that repository id, so a pull request from a fork cannot assume the role.

This is also why `github_repo` is an input: the role only trusts one repository, and that name has to match `owner/name` exactly.

## Prerequisites

- Terraform 1.5 or newer
- AWS credentials that can create VPC, ELB, EC2, Auto Scaling, S3, IAM, CloudWatch and SNS resources
- `awscli` for the manual deploy path and for `ssm start-session`
- Maven and JDK 21, or a jar you already built

## Pointing the stack at your jar

`jar_path` is an ordinary Terraform variable, so `terraform/terraform.tfvars` is the normal place to set it once:

```hcl
jar_path = "/Users/me/PycharmProjects/simple-springboot/target/simple-springboot-0.1.0.jar"
```

With that in place, plain Terraform needs no flags — and `make ec2-apply` respects the file:

```bash
cd terraform && terraform apply      # jar_path comes from terraform.tfvars
make ec2-apply                 # same thing, from the repository root
```

The Makefile variables exist because `ec2-up` builds the jar before it hands over a path:

| Variable | Default | What it does |
|---|---|---|
| `EC2_APP_DIR` | `../simple-springboot` | Maven project to package when `EC2_JAR` is empty |
| `EC2_JAR` | empty → newest `target/*.jar` | jar to upload; skips the build |
| `MVN` | `mvn` | Maven binary when it is not on `PATH` |

```bash
make ec2-up                                        # package ../simple-springboot, upload, apply
make ec2-up EC2_APP_DIR=/Users/me/work/my-app      # package some other project
make ec2-up EC2_JAR=/Users/me/build/app-1.2.3.jar  # skip the build, upload this jar
make ec2-up EC2_APP_DIR=../my-app MVN=./mvnw       # use the Maven wrapper
make ec2-plan EC2_JAR=/Users/me/build/app.jar      # plan first, same jar
```

`make ec2-up` passes `-var`, which outranks `terraform.tfvars`, because it just built a fresh jar and wants that exact one uploaded. Precedence is Terraform's own: defaults < `terraform.tfvars` < `*.auto.tfvars` < `TF_VAR_jar_path` < `-var`.

`jar_path` takes an absolute path or one relative to `terraform/` (`abspath()` resolves both, so `/Users/...` is not glued onto the module path). Empty `jar_path` means "do not upload" — that is the branch CI uses, and the one `ec2-destroy` uses, so teardown never needs a jar on disk.

The minimum your application needs is a fat jar that:

- listens on `0.0.0.0:$app_port` (8080 by default), not `127.0.0.1`
- answers `health_check_path` (`/actuator/health` by default) with 2xx or 3xx
- starts within 60 seconds, the grace period before health checks count

[simple-springboot](https://github.com/MeshGuard-Labs/simple-springboot) is a separate sample project if you want a working starting point.

## Operating it

```bash
# a shell without SSH: no key pair, no port 22 open
aws ssm start-session --target <instance-id>

# application logs
journalctl -u app -f
systemctl status app

# what the load balancer sees
curl http://<alb-dns>/actuator/health
```

The instance role carries `AmazonSSMManagedInstanceCore` for that session. There is nothing to open inbound for it.

### Logs

stdout and stderr go to `/var/log/app/app.log` through `StandardOutput=append:`, and the CloudWatch agent ships that one file to the log group `/<project>/app`, one stream per instance id:

```bash
aws logs tail "/cloud-in-ten-ec2/app" --follow
aws logs tail "/cloud-in-ten-ec2/app" --since 30m --format short
```

Retention is `log_retention_days` (14 by default) — a log group without retention keeps data forever, which is how a demo account ends up with a bill. Nothing else on the host is collected: journald and system logs stay local, and `journalctl -u app -f` over SSM covers them when you need them. The agent is installed by `user_data`, so it adds roughly 30 seconds to the first boot and nothing to the running instance.

## Rollback

Artifacts are versioned, and every upload also lands under `releases/<sha>/app.jar`. Point `current.jar` back at the previous sha and refresh:

```bash
aws s3 cp "s3://$BUCKET/releases/<old-sha>/app.jar" "s3://$BUCKET/app/current.jar"
aws autoscaling start-instance-refresh --auto-scaling-group-name "$ASG"
```

The refresh is rolling with `min_healthy_percentage = 100`, so a broken jar fails the refresh and traffic never leaves the instance that still works. There is no blue/green listener switch here; instant cutover is a second target group plus CodeDeploy, which doubles the moving parts.

## What actually takes the time

| Step | Wall clock |
|---|---|
| `terraform init` (AWS provider, 158 MB) | 20s–10min, network dependent |
| VPC, subnets, routes, security groups | 30–40s |
| Load balancer and target group | ~3 min |
| Instance boot, JRE install, jar download, first health check | 60–90s |
| **Total, first run** | **5–8 min** |

A redeploy that changes only the jar replaces the instance: about two minutes, no downtime, because the replacement must pass health before the old one is removed.

## Cost

Defaults, `us-east-1`, one `t3.micro` running:

| Resource | Approx. monthly |
|---|---|
| EC2 t3.micro | 7.50 USD |
| Application Load Balancer | 16–20 USD |
| EBS root volume, 8 GB gp3 | ~0.65 USD |
| S3 artifacts, a few hundred MB | <0.10 USD |
| CloudWatch alarms, two | <0.20 USD |
| **Total** | **~25 USD** |

Hourly, for a short experiment: about 0.053 USD/hour, so ten minutes of the whole stack costs under one cent. `make ec2-destroy` when you are done.

## Design decisions worth knowing

**No NAT gateway.** The instance sits in a public subnet with a public IP, and its security group only accepts traffic from the load balancer. A NAT gateway would add about 32 USD per month; an app that only serves HTTP does not need outbound access. If yours calls a third-party API at boot, add a NAT gateway or VPC endpoints — that is the one thing this template deliberately leaves out.

**No HTTPS.** A certificate means a domain, an ACM validation record, and a DNS wait outside your control. That is a separate template, not a checkbox here.

**No SSH.** No key pair, no port 22. `aws ssm start-session` gets you a shell, and the instance role carries the SSM policy for it.

**The jar is a Terraform object.** `source` plus a sha256 `source_hash` keeps the 22 MB payload out of state while still detecting content changes. `etag = filemd5(...)` does not work here: S3 returns a multipart etag for a file that size, so it never matches and the object re-uploads on every apply.

**The jar hash goes into `user_data`.** A new jar changes the launch template, which triggers the ASG instance refresh. Nothing else has to remember to call `start-instance-refresh` locally.

**`min_healthy_percentage = 100`.** With `desired_capacity = 1`, a lower percentage allows the group to drop to zero healthy instances mid-roll. This one makes the replacement prove itself first.

**Rolling, not blue/green.** Replace in place. Instant cutover needs a second target group plus CodeDeploy, which doubles the moving parts.

**Lock file not committed.** The constraint is `~> 5.60` and `.terraform.lock.hcl` is ignored so a fresh clone resolves a current 5.x build for its own platform. Run `terraform providers lock -platform=linux_amd64 -platform=darwin_amd64` in `terraform/` and commit the file if you want reproducible provider versions across machines and CI.

## Known limits

- **One instance by default.** `max_size = 2` allows a second one, but no scaling policy is attached, so nothing creates it.
- **Boot-time download.** `user_data` fetches the jar once at launch, so a new jar needs a new instance. Terraform triggers that when `jar_path` changes (the sha goes into `user_data`, the launch template rotates, the ASG refreshes); a hand upload to S3 still needs `start-instance-refresh`.
- **Rolling replace, not blue/green.** Roughly two minutes of overlap per deploy.
- **First apply on a fresh account can look scary.** Creating the group makes AWS create the `AWSServiceRoleForAutoScaling` service-linked role, and the first scaling activity is sometimes rejected before that role propagates — the log line reads `Access denied when attempting to assume role .../AWSServiceRoleForAutoScaling`. The group retries on its own about a minute later and succeeds, so `ignore_failed_scaling_activities = true` keeps Terraform from failing the apply over it. If you ever see the error anyway, apply again; nothing is broken.
- **No patch automation.** The AMI is whatever `al2023-ami-2023.*` resolved to on the last apply. Re-apply or refresh instances periodically to pick up updates.
- **Java 21 only.** The script installs `java-21-amazon-corretto-headless`; another runtime means editing `templates/user-data.sh.tftpl`.
- **The alarms are defined, not yet exercised.** They have never fired in a real deployment, so treat their thresholds as a starting point.

## Not included

- HTTPS / custom domain (ACM + Route53)
- RDS or any database
- Scaling policies (the group allows two instances, nothing creates them)
- Multi-environment setup (workspaces or separate state)
- GCP and Alibaba Cloud equivalents

## License

MIT. See [LICENSE](LICENSE).

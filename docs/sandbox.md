# Dedicated operator sandbox host

The data-plane stacks allocate one independent KVM machine when `sandbox` is
set. The default is null. The host never enrolls as a Firework service node.
Its API and UI use the same dedicated HTTPS origin. The supervisor manages
jailed VMs independently of the HTTPS process.

## Build and configuration

1. Check out the matching Firework core revision with the host's `sandbox/`
   directory. From `packer/sandbox`, initialize Packer and build the desired
   provider source. Record the resulting immutable AMI ID or GCP image name
   from `sandbox-manifest.json`. The AWS builder selects AL2023 Linux 6.1.
   Both builders verify the x86-64 Firecracker/jailer archive and guest kernel.

   ```sh
   packer init .
   packer build -only=amazon-ebs.sandbox -var sandbox_source=/path/to/firework/sandbox .
   packer build -only=googlecompute.sandbox -var gcp_project=PROJECT -var sandbox_source=/path/to/firework/sandbox .
   ```

2. Publish the approved GitOps catalog to the configured images bucket. The
   host reads `sandbox/catalog.json` and the content-addressed root disk. For
   GCS, enable uniform bucket-level access for conditional IAM. Verify that
   the catalog records the guest init built from the pinned Firework main
   revision before rollout.
3. Create two secrets in Secrets Manager or Secret Manager. The sandbox
   token secret holds a fresh opaque token. Provision it independently of the
   status operator token. The TLS secret is a JSON object with `certificate`
   (PEM chain for the sandbox DNS name) and `private_key` (PEM key). Terraform
   takes references only. Grant operators access to the sandbox token.
4. Configure the data-plane stack. Use full secret ARNs and an AMI ID on AWS,
   or secret IDs and a versioned image self-link on GCP. The example uses
   documentation addresses. Substitute the operator network and actual IDs.

   ```hcl
   sandbox = {
     image         = "PINNED_SANDBOX_IMAGE"
     token_secret  = "SANDBOX_TOKEN_SECRET"
     tls_secret    = "SANDBOX_TLS_SECRET"
     allowed_cidrs = ["192.0.2.10/32"]
     volume_gib    = 32
     cpu           = 2
     memory_mib    = 4096
     max_seconds   = 3600
     dns           = "1.1.1.1"
     blocked_cidrs = []
   }
   ```

   Add any deployment networks using publicly routable address ranges to
   `blocked_cidrs`. The host also blocks private/reserved ranges, its own
   public address, peers and traffic addressed to the host. The dedicated
   instance is an AWS m8i.xlarge with nested virtualization or a GCP
   n2-standard-4 with nested virtualization. Confirm provider availability
   in the selected zone and that the organization permits nested KVM.

5. Set the control-plane `sandbox_url` to the data-plane `sandbox_url` output
   (https://sandbox followed by the deployment domain). Deploy a control-plane
   revision with sandbox link support. The status UI then links to the host.
   Inspect both services with `systemctl status firework-sandbox-{api,supervisor}`.
   To refresh secrets on an existing host, rerun
   `sudo /usr/local/sbin/firework-sandbox-bootstrap` and restart
   `firework-sandbox-api` to load its updated certificate.

## Provider acceptance

Record the provider's instance image ID, machine type, `uname -r` and
`firecracker --version` from the exact host under test. Confirm /dev/kvm
and the expected ext4 UUID at /srv/sandbox. Start the approved environment,
stop the API and observe expiry, then restart the API. Check the fixture's
marker before and after a second boot and same-host reboot. On stop and
expiry, check that the host reports an unconfirmed guest flush. The workspace
uses Firecracker Writeback mode. Verify a write flushed inside the guest
survives stop and restart, with the fixture marker as a separate readiness
check. Buffered guest writes can be lost when the VM stops. Exercise two
network-enabled environments
and one without a NIC. Verify DNS, public egress, denied host, metadata,
private and peer access, and denied unsolicited ingress.

The example targets same-host reboot. Disk deletion through Terraform destroy
or a change that replaces the underlying volume can remove retained workspaces.

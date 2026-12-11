# Security Policy

We take the security of Virto Commerce seriously. Thank you for helping us keep the platform
and its users safe. This policy applies to every repository of the Virto Commerce GitHub
organization, including the .NET backend modules and the Vue frontend.

**Please do not report security vulnerabilities through public GitHub issues, discussions,
pull requests, or any other public channel.**

## Reporting a vulnerability

Submit a ticket at [help.virtocommerce.com](https://help.virtocommerce.com/support/tickets/new),
the Virto Commerce Helpdesk. You do not need an account: enter your email address, start the
subject with **Security vulnerability**, and describe the issue. We handle security tickets
privately and follow up with you in the same ticket.

### What to include

To help us triage quickly, please include as much of the following as you can:

- Affected repository, module or package, and version(s) (commit, tag, or NuGet / npm version)
- Type of issue (for example: injection, broken authentication or authorization, XSS, SSRF,
  insecure deserialization, sensitive data exposure)
- Step-by-step instructions to reproduce, and a proof of concept if possible
- Impact: what an attacker could achieve, and under which configuration
- Any known workaround or mitigation
- Whether the issue is already known to others or has been disclosed anywhere
- How you would like to be credited (name / GitHub handle), or that you prefer to stay anonymous

Please do not access, modify, or delete data that does not belong to you, do not degrade
service for others, and do not test against production systems you do not own, including Virto Cloud
environments of our customers. Use a local or test installation.

## How we handle a report

We follow coordinated disclosure: nothing is made public until a fix or workaround is available
and our customers have had time to apply it.

1. **Acknowledge.** We confirm that we received your report.
2. **Triage.** We reproduce the issue, assess its severity (CVSS) and the affected versions, and
   tell you whether we accept it as a vulnerability. If we decline, we explain why.
3. **Fix privately.** We prepare and review the fix in private, so the vulnerability is not
   revealed by public commits or pull requests before release. We may invite you to review the
   fix.
4. **Notify customers privately.** Before any public disclosure, we inform affected customers privately
   and give them the fixed version or a workaround.
5. **Confirm.** We confirm that the fix resolves the issue (with you, where possible) and that
   patched versions are available for all supported version lines.
6. **Publish.** Only then do we publish a GitHub Security Advisory for the affected
   repository and, where applicable, request a CVE identifier. We credit you in the advisory
   unless you ask us not to.

We will keep you informed of progress throughout the process. Please keep the vulnerability
confidential until we publish the advisory, or until we agree on a disclosure date together.

## Supported versions

Security fixes are provided for:

- the latest **Edge** release, and
- every **stable** release until its **end-of-life** date.

Releases past their end-of-life date do not receive security fixes. Current releases and their
dates are listed in
[Virto Commerce 3 stable releases](https://docs.virtocommerce.org/platform/user-guide/latest/versions/virto3-products-versions/).

If you use an unsupported version, please upgrade to a supported version to receive security
fixes.

## Scope

In scope: source code in the public repositories of the Virto Commerce organization and the
packages built from them.

Out of scope (please report these to the respective owner instead):

- Vulnerabilities in third-party dependencies that are not caused by how Virto Commerce uses
  them (report to the upstream project; tell us if Virto Commerce is affected)
- Customer-specific deployments, customizations, or hosting configurations not maintained by us
- Findings from automated scanners without a demonstrated impact
- Social engineering, physical attacks, and denial-of-service through volumetric traffic

Thank you for helping keep Virto Commerce and its users safe.

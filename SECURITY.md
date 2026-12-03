# Security Policy

We take the security of Virto Commerce seriously. Thank you for helping us keep the platform
and its users safe. This policy applies to every repository of the Virto Commerce GitHub
organization, including the .NET backend modules and the Vue frontend.

**Please do not report security vulnerabilities through public GitHub issues, discussions,
pull requests, or any other public channel.**

## Reporting a vulnerability

### Preferred: GitHub private vulnerability reporting

1. Open the repository that contains the vulnerability.
2. Go to the **Security** tab and click **Report a vulnerability**.
3. Fill in the form and submit it.

The report is visible only to you and to the maintainers of that repository. You can follow up
and discuss the issue with us in the same private advisory.

If you are not sure which repository is affected, report it in
[vc-platform](https://github.com/VirtoCommerce/vc-platform/security/advisories/new). We will
handle it there, or open an advisory in the right repository and credit you in it.

### Fallback: email

If the **Report a vulnerability** button is not available for the repository, or you cannot use
GitHub, email us at **<SECURITY_CONTACT_EMAIL>**.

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
3. **Fix privately.** We prepare and review the fix in private (on GitHub, in a private
   security advisory and its temporary private fork), so the vulnerability is not revealed by
   public commits or pull requests before release. We may invite you to review the fix.
4. **Notify customers privately.** Before any public disclosure, we inform affected customers privately
   and give them the fixed version or a workaround.
5. **Confirm.** We confirm that the fix resolves the issue (with you, where possible) and that
   patched versions are available for all supported version lines.
6. **Publish.** Only then do we publish a GitHub Security Advisory for the affected
   repository and, where applicable, request a CVE identifier. We credit you in the advisory
   unless you ask us not to.

We will keep you informed of progress throughout the process. Please keep the vulnerability
confidential until we publish the advisory, or until we agree on a disclosure date together.

### Proposed response timelines

> **Proposed: these targets are suggestions for internal review, not commitments yet.**
> They are measured in business days from the moment we receive the report.

| Stage | Proposed target |
|-------|-----------------|
| Acknowledge receipt | within 2 business days |
| Initial triage result (accepted / declined, preliminary severity) | within 5 business days |
| Status updates to the reporter | at least every 10 business days until resolved |
| Fix or workaround available, Critical (CVSS 9.0-10.0) | within 7 calendar days of triage |
| Fix or workaround available, High (CVSS 7.0-8.9) | within 30 calendar days of triage |
| Fix or workaround available, Medium (CVSS 4.0-6.9) | within 60 calendar days of triage |
| Fix or workaround available, Low (CVSS 0.1-3.9) | within 90 calendar days of triage, or next regular release |
| Private customer notification before public disclosure | at least 7 calendar days before publication (Critical/High), or with the release |
| Public advisory | after customer notification window ends; target no later than 90 calendar days after the report |

If a vulnerability is being actively exploited, we may shorten these windows. If a fix needs
more time, we will tell you why and agree on a new date with you.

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

## Safe harbor

> **Proposed: needs legal review before publishing.**

We will not take legal action against anyone who reports a vulnerability in good faith and in
line with this policy. This applies to good-faith research on local or test installations,
regardless of the license tier the researcher uses the software under. If in doubt, contact us at <SECURITY_CONTACT_EMAIL> before you proceed.

Thank you for helping keep Virto Commerce and its users safe.

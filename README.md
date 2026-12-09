# Helios Equipment Services (HES)

A Salesforce solution for Helios Equipment Services, an industrial cooling and compressed-air equipment company. The org supports the full commercial and service lifecycle: web enquiries and lead conversion, stage-disciplined opportunity management, discount approvals, post-win equipment and coverage creation, email and web case intake, regional routing, capacity-based scheduling, reporting, dashboards and an Agentforce support agent.

The project uses Salesforce API version **68.0**. Declarative automation (Flow, validation rules, approval processes, reports, dashboards and Lightning apps) is used wherever it meets the requirement; Apex is used for the capacity-scheduling engine, the coverage lookup action and agent-facing services.

## Solution Overview

| Area                | What it covers                                                                                                                                     |
| ------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------- |
| Sales               | Web-to-Lead, lead conversion field mapping, guided opportunity stages, deal health, discount approval, post-win equipment and draft coverage plans |
| Case intake         | Email-to-Case, Web-to-Case, channel-specific acknowledgements, junk handling, regional queue assignment                                            |
| Service handling    | Technical and Billing record types, required skills, live coverage position, closure and reopen lifecycle                                          |
| Capacity scheduling | Apex fill-and-spill planner using engineer working hours, Business Hours and holidays, with replanning and nightly maintenance                     |
| Analytics           | Custom report type, service and sales reports, two dashboards and two Lightning apps                                                               |
| Agentforce          | Prompt templates, screen and autolaunched flows, coverage Apex action and a least-privilege agent user                                             |
| Sample data         | Repeatable Node.js seed for the Appendix B data set                                                                                                |

## Repository Structure

```text
force-app/main/default/     Salesforce metadata (objects, Apex, Flow, permissions, reports, dashboards, apps)
manifest/package.xml        Full metadata manifest used for deploy and retrieve
scripts/seed/               Sample data seed (seed.cjs and config.json)
scripts/apex/               Anonymous Apex helpers
scripts/soql/               Saved SOQL queries
config/                     Scratch org definition
sfdx-project.json           Salesforce DX project configuration (API 68.0)
```

## Prerequisites

- **Salesforce CLI** - [Install the Salesforce CLI](https://developer.salesforce.com/docs/atlas.en-us.sfdx_setup.meta/sfdx_setup/sfdx_setup_install_cli.htm).
- **VS Code with the Salesforce Extension Pack** (recommended) - [Installation instructions](https://developer.salesforce.com/docs/platform/sfvscode-extensions/guide/install.html).
- **A Developer Edition org** - [Sign up for a free org](https://developer.salesforce.com/signup). The project targets API 68.0.
- **Node.js 22 or later** - Required by the sample data seed.
- **Git** - The repository uses `main` and `development` branches.

## Getting Started

Clone the repository and install the Node.js dependencies:

```powershell
git clone https://github.com/raka-30268/helios-equipment-services.git
cd helios-equipment-services
npm install
```

Authorize the target org. The examples below use the alias `HES-DEV`:

```powershell
sf org login web --alias HES-DEV
```

Deploy the project metadata:

```powershell
sf project deploy start --manifest manifest/package.xml --target-org HES-DEV
```

Open the org:

```powershell
sf org open --target-org HES-DEV
```

## Deploy and Retrieve Metadata

The full manifest is `manifest/package.xml`. Use it to deploy or retrieve the complete org configuration, not just the files changed in one task.

Deploy everything in the manifest:

```powershell
sf project deploy start --manifest manifest/package.xml --target-org HES-DEV
```

Retrieve the whole manifest:

```powershell
sf project retrieve start --manifest manifest/package.xml --target-org HES-DEV
```

Review the retrieved changes before committing:

```powershell
git status --short
git diff
```

A full retrieve can take several minutes. If the CLI reports a retrieve ID and the download times out, keep the ID and check the job status before starting another retrieve.

## Sample Data Seed

The repository includes a repeatable seed script for the Helios sample data set. It creates the sales, service, equipment, coverage, capacity and Knowledge records used by the reports, dashboards and scheduling demos: 25 accounts, 60 contacts, 8 products, 120 equipment units, 30 coverage plans, 40 opportunities, 250 cases, 8 engineer users and 10 published Knowledge articles.

### Seed Prerequisites

- Node.js 22 or later.
- Project dependencies installed with `npm install`.
- An authorized target org: `sf org login web --alias HES-DEV`.
- The project metadata deployed to that org, including the `HES_Data_Load_Bypass` permission set. Assign it to the loading user.
- Permission for the loading user to create Knowledge articles.
- A Developer Edition org with **Set Audit Fields upon Record Creation** enabled and **Create Audit Fields** granted, because the seed sets historical opportunity dates.
- The configured regions, queues, Case record types, standard price book and discount approval process must already exist. Run the check mode to see any missing prerequisite.

### Run the Seed

From the project root:

```powershell
npm run seed -- --check
npm run seed -- --apply
npm run seed -- --verify
```

| Mode       | Purpose                                                                           |
| ---------- | --------------------------------------------------------------------------------- |
| `--check`  | Read-only. Confirms the org, permissions and prerequisites without changing data. |
| `--apply`  | Creates any missing sample records and reuses existing ones.                      |
| `--verify` | Read-only. Runs the acceptance checks against the loaded data.                    |

To use a different configuration file:

```powershell
npm run seed -- --apply --config scripts/seed/config.json
```

The default configuration is `scripts/seed/config.json`. It defines the target org alias, API version, record prefix, regions, engineers, article content and required volumes. Set `contactInbox` to a Gmail inbox you control before loading; the seed derives plus-addressed contact emails from it.

`--apply` is safe to rerun. Records are matched on stable seed keys (for example `HES-SEED-ACCOUNT-001`, contact email, product code or serial number), so existing records are reused rather than duplicated. The script never deletes records; to rebuild from empty, use a clean org or remove the `HES-SEED-*` records first.

Each run writes a JSON report to `.sf/seed/<orgId>-<mode>.json`.

## Project Website

The Helios Equipment Services website is hosted at [https://raisulkayesraka.github.io/HES-Website/](https://raisulkayesraka.github.io/HES-Website/). It provides the public intake forms used by this org:

- **Web-to-Lead** - the website enquiry form creates leads through standard Web-to-Lead.
- **Web-to-Case** - the service request form at [https://raisulkayesraka.github.io/HES-Website/index.html#service](https://raisulkayesraka.github.io/HES-Website/index.html#service) creates cases through standard Web-to-Case and returns to [thank-you.html](https://raisulkayesraka.github.io/HES-Website/thank-you.html).

## Testing

Run the Apex tests against the authenticated org:

```powershell
sf apex run test --target-org HES-DEV --test-level RunLocalTests --wait 30 --result-format human
```

To run only the project test classes:

```powershell
sf apex run test --target-org HES-DEV --class-names CaseSchedulingServiceTest,EquipmentCoverageActionTest,CaseReplyDraftServiceTest,ServiceCaseCreationFlowTest,HESAgentPermissionsTest --wait 30 --result-format human
```

The test classes cover the scheduling engine (including bulk and negative paths), the coverage lookup action and its sharing behaviour, the Apex prompt invocation, the agent case-creation flow and the agent user's least-privilege permissions.

## Branching

- `main` - stable branch.
- `development` - integration branch.
- `feat/capacity-scheduling` - shared branch for the CAP requirements.
- `feat/analytics` - shared branch for the AN requirements.
- `feat/ai` - shared branch for the AI requirements.
- `<type>/<short-description>` - other work, for example `feat/sample-data-seed` or `fix/case-routing`.

Create category branches from `development`, make one implementation commit per requirement, merge the category branch back into `development`, and merge `development` into `main` at milestones. Commit messages follow the conventional format, for example `feat(service): add capacity scheduling` or `fix(case): correct regional routing`.

## Additional Resources

- [Salesforce DX Developer Guide](https://developer.salesforce.com/docs/atlas.en-us.sfdx_dev.meta/sfdx_dev/)
- [Salesforce CLI Command Reference](https://developer.salesforce.com/docs/atlas.en-us.sfdx_cli_reference.meta/sfdx_cli_reference/)
- [Salesforce CLI Installation Guide](https://developer.salesforce.com/docs/atlas.en-us.sfdx_setup.meta/sfdx_setup/sfdx_setup_intro.htm)
- [Apex Developer Guide](https://developer.salesforce.com/docs/atlas.en-us.apexcode.meta/apexcode/)
- [Salesforce Flow Builder](https://help.salesforce.com/s/articleView?id=sf.flow.htm&type=5)
- [Salesforce VS Code Extensions](https://developer.salesforce.com/tools/vscode/)

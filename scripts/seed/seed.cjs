/*  Seed sample data. Requires Node 22+, npm install, and an authenticated sf org.
 * npm run seed -- --check                 read-only prerequisites
 * npm run seed -- --apply                 create/resume the dataset
 * npm run seed -- --verify                read-only acceptance checks
 * Optional: --config path/to/config.json. No credentials are stored here.
 * Reruns reuse natural seed keys, including after a partial failure. No deletes.
 */
"use strict";
const fs = require("node:fs");
const path = require("node:path");
const { Org } = require("@salesforce/core");
const args = process.argv.slice(2);
const modes = args.filter((a) =>
  ["--check", "--apply", "--verify"].includes(a)
);
const configIndex = args.indexOf("--config");
if (
  modes.length !== 1 ||
  args.filter((a) => a === "--config").length > 1 ||
  (configIndex >= 0 &&
    (!args[configIndex + 1] || args[configIndex + 1].startsWith("--"))) ||
  args.some(
    (a, i) =>
      !["--check", "--apply", "--verify", "--config"].includes(a) &&
      !(configIndex >= 0 && i === configIndex + 1)
  )
) {
  throw new Error(
    "Choose exactly one: --check, --apply, --verify; optionally --config <file>."
  );
}
const cfg = JSON.parse(
  fs.readFileSync(
    configIndex < 0
      ? path.join(__dirname, "config.json")
      : args[configIndex + 1],
    "utf8"
  )
);
const quote = (value) =>
  `'${String(value).replace(/\\/g, "\\\\").replace(/'/g, "\\'")}'`;
const key = (kind, i) =>
  `${cfg.prefix}-${kind}-${String(i + 1).padStart(3, "0")}`;
const chunks = (rows, size = 20) =>
  Array.from({ length: Math.ceil(rows.length / size) }, (_, i) =>
    rows.slice(i * size, (i + 1) * size)
  );
const demand = (condition, message) => {
  if (!condition) throw new Error(message);
};
let c, orgId, today;
const summary = { created: {}, reused: {}, warnings: [] };
const date = (offset) =>
  new Date(new Date(`${today}T12:00:00Z`).getTime() + offset * 86400000)
    .toISOString()
    .slice(0, 10);
async function query(soql) {
  let page = await c.query(soql),
    rows = [...page.records];
  while (!page.done) {
    page = await c.queryMore(page.nextRecordsUrl);
    rows.push(...page.records);
  }
  return rows;
}
async function one(soql) {
  const rows = await query(soql);
  demand(
    rows.length === 1,
    `Expected one record: ${soql}; found ${rows.length}`
  );
  return rows[0];
}
async function write(type, operation, rows) {
  for (const batch of chunks(rows)) {
    const result = await c.sobject(type)[operation](batch, { allOrNone: true });
    const results = Array.isArray(result) ? result : [result];
    demand(
      results.every((r) => r.success),
      `${type} ${operation}: ${JSON.stringify(results.filter((r) => !r.success))}`
    );
    results.forEach((r, i) => {
      if (r.id) batch[i].Id = r.id;
    });
  }
}
// Query before every create phase: the server, not a local checkpoint, is authoritative.
async function ensure(type, identity, wanted) {
  demand(
    new Set(wanted.map((r) => String(r[identity]).toLowerCase())).size ===
      wanted.length,
    `Duplicate planned ${type} keys`
  );
  const found = [];
  for (const batch of chunks(wanted, 100)) {
    if (batch.length) {
      const filter = `${identity} IN (${batch.map((r) => quote(r[identity])).join(",")})`;
      if (type === "Knowledge__kav") {
        for (const status of ["Draft", "Online"])
          found.push(
            ...(await query(
              `SELECT Id,${identity} FROM ${type} WHERE PublishStatus=${quote(status)} AND Language='en_US' AND ${filter}`
            ))
          );
      } else
        found.push(
          ...(await query(`SELECT Id,${identity} FROM ${type} WHERE ${filter}`))
        );
    }
  }
  const byKey = new Map();
  for (const row of found) {
    const k = String(row[identity]).toLowerCase();
    demand(
      !byKey.has(k),
      `Ambiguous existing ${type}.${identity}: ${row[identity]}`
    );
    byKey.set(k, row);
  }
  const missing = wanted.filter(
    (r) => !byKey.has(String(r[identity]).toLowerCase())
  );
  await write(type, "create", missing);
  summary.created[type] = (summary.created[type] || 0) + missing.length;
  summary.reused[type] =
    (summary.reused[type] || 0) + wanted.length - missing.length;
  console.log(
    `${type}: created ${missing.length}, reused ${wanted.length - missing.length}`
  );
  return wanted.map((r) => ({
    ...r,
    Id: byKey.get(String(r[identity]).toLowerCase())?.Id || r.Id
  }));
}
async function user(username) {
  return one(
    `SELECT Id,Username,IsActive,ManagerId,Daily_Working_Hours__c,Is_Scheduled__c FROM User WHERE Username=${quote(username)}`
  );
}
async function preflight() {
  demand(
    /^[A-Za-z0-9-]+$/.test(cfg.prefix),
    "prefix must contain only letters, digits and hyphens"
  );
  demand(
    /^[^+@\s]+@gmail\.com$/.test(cfg.contactInbox),
    "contactInbox must be the controlled Gmail inbox, without a plus alias"
  );
  demand(
    cfg.engineers.length >= 8 &&
      new Set(cfg.engineers.map((e) => e.username.toLowerCase())).size ===
        cfg.engineers.length,
    "Configure at least eight distinct engineer usernames"
  );
  const minima = {
    accounts: 25,
    contacts: 60,
    products: 8,
    equipment: 120,
    plans: 30,
    opportunities: 40,
    cases: 250
  };
  for (const [k, minimum] of Object.entries(minima))
    demand(
      Number.isInteger(cfg.volumes[k]) && cfg.volumes[k] >= minimum,
      `${k} must be an integer >= ${minimum}`
    );
  demand(
    cfg.volumes.contacts >= cfg.volumes.accounts * 2 &&
      new Set(cfg.regions).size >= 3 &&
      cfg.articles.length >= 10,
    "Need two contacts per account, three regions and ten articles"
  );
  demand(
    new Set(cfg.articles.map((a) => a.slug)).size === cfg.articles.length,
    "Article slugs must be unique"
  );
  const org = await one("SELECT Id,Name,OrganizationType FROM Organization");
  orgId = org.Id;
  demand(
    org.OrganizationType === "Developer Edition",
    "This seed is restricted to a Developer Edition org"
  );
  const identity = await c.identity();
  const bypass = await one(
    "SELECT Id FROM PermissionSet WHERE Name='HES_Data_Load_Bypass'"
  );
  demand(
    (
      await query(
        `SELECT Id FROM PermissionSetAssignment WHERE AssigneeId=${quote(identity.user_id)} AND PermissionSetId=${quote(bypass.Id)}`
      )
    ).length === 1,
    "Assign HES_Data_Load_Bypass to the loading user before running"
  );
  const opportunity = await c.sobject("Opportunity").describe();
  demand(
    opportunity.fields.find((f) => f.name === "CreatedDate")?.createable,
    "Enable Set Audit Fields upon Record Creation and grant CreateAuditFields for historical opportunity ages"
  );
  const regions = (await c.sobject("Account").describe()).fields
    .find((f) => f.name === "Region__c")
    .picklistValues.filter((v) => v.active)
    .map((v) => v.value);
  demand(
    cfg.regions.every((r) => regions.includes(r)),
    "Configured regions must match Account.Region__c"
  );
  const owner = await user(cfg.approvalOwnerUsername),
    manager = await user(cfg.approvalManagerUsername);
  demand(
    owner.IsActive && manager.IsActive && owner.Id !== manager.Id,
    "Approval owner and manager must be different active users"
  );
  demand(
    !owner.ManagerId || owner.ManagerId === manager.Id,
    "Approval owner has a different manager; existing hierarchy will not be overwritten"
  );
  demand(
    owner.ManagerId || cfg.setApprovalManagerIfMissing,
    "Approval owner needs a manager"
  );
  await one(
    "SELECT Id FROM ProcessDefinition WHERE DeveloperName='Opportunity_Discount_Approval' AND State='Active'"
  );
  const profile = await one(
    `SELECT Id,UserLicenseId FROM Profile WHERE Name=${quote(cfg.engineerProfile)}`
  );
  const license = await one(
    `SELECT TotalLicenses,UsedLicenses FROM UserLicense WHERE Id=${quote(profile.UserLicenseId)}`
  );
  let activeMissing = 0;
  for (let i = 0; i < cfg.engineers.length; i++) {
    const spec = cfg.engineers[i],
      generated = `${cfg.prefix.toLowerCase()}.engineer${i + 1}.${orgId.toLowerCase()}@example.invalid`;
    const rows = await query(
      `SELECT Id,Username,IsActive,Daily_Working_Hours__c,Is_Scheduled__c FROM User WHERE Username IN (${quote(spec.username)},${quote(generated)})`
    );
    demand(rows.length <= 1, `Ambiguous engineer identity: ${spec.username}`);
    spec.resolved = rows[0];
    spec.generatedUsername = generated;
    if (!rows.length && spec.activeIfCreated) activeMissing++;
  }
  demand(
    activeMissing <= license.TotalLicenses - license.UsedLicenses,
    `Need ${activeMissing} free Salesforce licences for missing active engineers`
  );
  demand(
    cfg.engineers.some((e) =>
      e.resolved
        ? e.resolved.IsActive &&
          e.resolved.Is_Scheduled__c &&
          e.resolved.Daily_Working_Hours__c > 0
        : e.activeIfCreated && e.scheduled && e.hours > 0
    ),
    "Need at least one active, scheduled engineer for capacity demonstrations"
  );
  await one(
    `SELECT Id FROM PermissionSet WHERE Name=${quote(cfg.engineerPermissionSet)}`
  );
  const rt = await query(
    "SELECT Id,DeveloperName FROM RecordType WHERE SobjectType='Case' AND DeveloperName IN ('Technical','Billing') AND IsActive=true"
  );
  demand(rt.length === 2, "Technical and Billing Case record types must exist");
  const queues = await query(
    "SELECT Id,DeveloperName FROM Group WHERE Type='Queue'"
  );
  const queueNames = [
    "Benelux_Technical",
    "DACH_Technical",
    "Nordics_Technical",
    "Southern_Europe_Technical",
    "UK_Ireland_Technical",
    "Billing"
  ];
  demand(
    queueNames.every((n) => queues.some((q) => q.DeveloperName === n)),
    "Required regional Technical and Billing queues are missing"
  );
  const pricebooks = await query(
    "SELECT Id,IsActive FROM Pricebook2 WHERE IsStandard=true"
  );
  demand(
    pricebooks.length === 1,
    "Exactly one standard price book is required"
  );
  demand(
    (await c.sobject("Knowledge__kav").describe()).createable,
    "Loading user needs Knowledge article creation rights"
  );
  console.log(
    `Target: ${cfg.targetOrg} / ${org.Name} / ${orgId}; API ${cfg.apiVersion}; reference date ${today}`
  );
  return {
    owner,
    manager,
    profile,
    rt: Object.fromEntries(rt.map((r) => [r.DeveloperName, r.Id])),
    queues: Object.fromEntries(queues.map((r) => [r.DeveloperName, r.Id])),
    pricebook: pricebooks[0].Id,
    pricebookActive: pricebooks[0].IsActive
  };
}
async function engineers(context) {
  const permission = await one(
    `SELECT Id FROM PermissionSet WHERE Name=${quote(cfg.engineerPermissionSet)}`
  );
  for (let i = 0; i < cfg.engineers.length; i++) {
    const spec = cfg.engineers[i];
    // Existing users are preserved in full, including hours, permissions and inactive state.
    if (spec.resolved) {
      console.log(
        `Engineer reused: ${spec.resolved.Username} (${spec.resolved.IsActive ? "active" : "inactive"})`
      );
      // Repair only a permission-assignment interruption for users created by this seed.
      if (
        spec.resolved.Username.toLowerCase() ===
          spec.generatedUsername.toLowerCase() &&
        !(
          await query(
            `SELECT Id FROM PermissionSetAssignment WHERE AssigneeId=${quote(spec.resolved.Id)} AND PermissionSetId=${quote(permission.Id)}`
          )
        ).length
      )
        await write("PermissionSetAssignment", "create", [
          { AssigneeId: spec.resolved.Id, PermissionSetId: permission.Id }
        ]);
      continue;
    }
    const row = {
      Username: spec.generatedUsername,
      LastName: `Seed Engineer ${i + 1}`,
      Alias: `hse${i + 1}`,
      Email: cfg.contactInbox,
      ProfileId: context.profile.Id,
      TimeZoneSidKey: "Europe/Brussels",
      LocaleSidKey: "en_GB",
      EmailEncodingKey: "UTF-8",
      LanguageLocaleKey: "en_US",
      IsActive: spec.activeIfCreated,
      Daily_Working_Hours__c: spec.hours,
      Is_Scheduled__c: spec.scheduled
    };
    await write("User", "create", [row]);
    await write("PermissionSetAssignment", "create", [
      { AssigneeId: row.Id, PermissionSetId: permission.Id }
    ]);
    spec.resolved = { ...row };
  }
  const inactive = cfg.engineers.filter((e) => !e.resolved.IsActive).length;
  if (inactive)
    summary.warnings.push(
      `${inactive} engineers are inactive and cannot receive scheduled work; licence constraints are preserved.`
    );
  if (!context.owner.ManagerId)
    await write("User", "update", [
      { Id: context.owner.Id, ManagerId: context.manager.Id }
    ]);
}
async function load(context) {
  await engineers(context); // Setup-object transactions are separate from business-object transactions.
  if (!context.pricebookActive)
    await write("Pricebook2", "update", [
      { Id: context.pricebook, IsActive: true }
    ]);
  const v = cfg.volumes;
  const accountNames = [
    "Aster",
    "Boreal",
    "Cobalt",
    "Delta",
    "Elm",
    "Fjord",
    "Granite",
    "Harbour",
    "Iris",
    "Juniper",
    "Kestrel",
    "Linden",
    "Meridian",
    "Northstar",
    "Orchard",
    "Pioneer",
    "Quartz",
    "Riverton",
    "Summit",
    "Trident",
    "Union",
    "Vale",
    "Westhaven",
    "Yarrow",
    "Zenith"
  ];
  const accounts = await ensure(
    "Account",
    "Name",
    Array.from({ length: v.accounts }, (_, i) => ({
      Name: `${key("ACCOUNT", i)} ${accountNames[i % accountNames.length]} Manufacturing`,
      AccountNumber: key("ACCOUNT", i),
      Region__c: cfg.regions[i % cfg.regions.length],
      OwnerId: context.owner.Id
    }))
  );
  const contacts = await ensure(
    "Contact",
    "Email",
    Array.from({ length: v.contacts }, (_, i) => ({
      FirstName: ["Alex", "Sam", "Morgan", "Jamie"][i % 4],
      LastName: key("CONTACT", i),
      AccountId: accounts[i % accounts.length].Id,
      Email: cfg.contactInbox.replace(
        "@",
        `+${key("contact", i).toLowerCase()}@`
      )
    }))
  );
  const families = ["Chiller", "Cooling Tower", "Compressor", "Air Dryer"];
  const products = await ensure(
    "Product2",
    "ProductCode",
    Array.from({ length: v.products }, (_, i) => ({
      Name: `Helios ${families[i % 4]} ${100 + i * 20}`,
      ProductCode: key("MODEL", i),
      IsActive: true
    }))
  );
  const entries = [];
  for (let i = 0; i < products.length; i++) {
    const found = await query(
      `SELECT Id FROM PricebookEntry WHERE Pricebook2Id=${quote(context.pricebook)} AND Product2Id=${quote(products[i].Id)}`
    );
    demand(
      found.length <= 1,
      "Multiple standard entries found; multi-currency requires an explicit currency configuration"
    );
    if (!found.length) {
      const row = {
        Pricebook2Id: context.pricebook,
        Product2Id: products[i].Id,
        UnitPrice: 4500 + i * 1750,
        IsActive: true
      };
      await write("PricebookEntry", "create", [row]);
      found.push(row);
    }
    entries.push(found[0]);
  }
  const stages = [
    "Qualification",
    "Needs Analysis",
    "Proposal/Price Quote",
    "Negotiation/Review",
    "Closed Won",
    "Closed Lost"
  ];
  const opportunities = await ensure(
    "Opportunity",
    "Name",
    Array.from({ length: v.opportunities }, (_, i) => ({
      Name: key("DEAL", i),
      AccountId: accounts[i % accounts.length].Id,
      OwnerId: context.owner.Id,
      Pricebook2Id: context.pricebook,
      StageName: "Qualification",
      CloseDate: date(stages[i % 6].startsWith("Closed") ? -7 - i : 7 + i),
      CreatedDate: `${date(-14 - i * 3)}T09:00:00.000Z`,
      Discount_Percent__c: [0, 5, 10, 15, 20, 25][i % 6],
      Equipment_Type__c: families[i % 4],
      Site_Postcode__c: `10${String(i).padStart(2, "0")}`
    }))
  );
  for (let i = 0; i < opportunities.length; i++) {
    const opp = opportunities[i],
      lines = await query(
        `SELECT Id FROM OpportunityLineItem WHERE OpportunityId=${quote(opp.Id)}`
      );
    if (!lines.length)
      await write("OpportunityLineItem", "create", [
        {
          OpportunityId: opp.Id,
          PricebookEntryId: entries[i % entries.length].Id,
          Quantity: 1 + (i % 3),
          UnitPrice: 4500 + (i % entries.length) * 1750
        }
      ]);
    const live = await one(
      `SELECT Id,StageName FROM Opportunity WHERE Id=${quote(opp.Id)}`
    );
    // Never reopen a won opportunity: its post-win flow must run just once.
    if (live.StageName === "Qualification" && stages[i % 6] !== "Qualification")
      await write("Opportunity", "update", [
        { Id: opp.Id, StageName: stages[i % 6] }
      ]);
  }
  const pendingCandidates = opportunities
    .filter((_, i) => i % 6 === 2 && i % 12 === 2)
    .slice(0, 3);
  for (const opp of pendingCandidates) {
    const instances = await query(
      `SELECT Id,Status FROM ProcessInstance WHERE TargetObjectId=${quote(opp.Id)}`
    );
    if (instances.some((p) => p.Status === "Pending")) continue;
    demand(
      !instances.length,
      `Seed approval already decided for ${opp.Name}; will not resubmit an existing decision`
    );
    await write("Opportunity", "update", [
      { Id: opp.Id, Discount_Percent__c: 20 }
    ]);
    const result = await c.request({
      method: "POST",
      url: `/services/data/v${cfg.apiVersion}/process/approvals/`,
      body: JSON.stringify({
        requests: [
          {
            actionType: "Submit",
            contextId: opp.Id,
            contextActorId: context.owner.Id,
            processDefinitionNameOrId: "Opportunity_Discount_Approval",
            skipEntryCriteria: false,
            comments: "Appendix B sample pending approval"
          }
        ]
      })
    });
    demand(
      result.length === 1 &&
        result[0].success &&
        result[0].instanceStatus === "Pending",
      `Approval submission failed: ${JSON.stringify(result)}`
    );
  }
  const oppIds = opportunities.map((r) => quote(r.Id)).join(",");
  const generatedEquipment = await query(
    `SELECT Id,Account__c,Product__c FROM Equipment__c WHERE Source_Opportunity__c IN (${oppIds})`
  );
  const generatedPlans = await query(
    `SELECT Id,Account__c FROM Coverage_Plan__c WHERE Source_Opportunity__c IN (${oppIds})`
  );
  const equipment = await ensure(
    "Equipment__c",
    "Serial_Number__c",
    Array.from(
      { length: Math.max(0, v.equipment - generatedEquipment.length) },
      (_, i) => ({
        Serial_Number__c: key("UNIT", i),
        Account__c:
          accounts[
            i < accounts.length ? i : Math.floor((i * i) / 7) % accounts.length
          ].Id,
        Product__c: products[i % products.length].Id,
        Status__c: "Installed",
        Installation_Date__c: date(-800 + i * 4),
        Site_Name__c: `Production site ${(i % 7) + 1}`,
        Site_Postcode__c: `20${String(i % 100).padStart(2, "0")}`
      })
    )
  );
  const plans = await ensure(
    "Coverage_Plan__c",
    "Name",
    Array.from(
      { length: Math.max(0, v.plans - generatedPlans.length) },
      (_, i) => ({
        Name: key("PLAN", i),
        Account__c: accounts[i % accounts.length].Id,
        Status__c: "Draft",
        Service_Level__c: ["Basic", "Standard", "Premium"][i % 3],
        Start_Date__c: date(-365),
        End_Date__c: date([-30, 14, 180][i % 3])
      })
    )
  );
  const links = [];
  for (const [i, plan] of plans.entries()) {
    // Leave every fifth unit deliberately uncovered; otherwise only link within its account.
    const covered = equipment
      .filter((e, j) => e.Account__c === plan.Account__c && j % 5 !== 0)
      .slice(0, 3);
    for (const unit of covered)
      links.push({
        Unique_Key__c: `${unit.Id}_${plan.Id}`,
        Equipment__c: unit.Id,
        Coverage_Plan__c: plan.Id,
        Coverage_Start_Date__c: plan.Start_Date__c,
        Coverage_End_Date__c: plan.End_Date__c
      });
  }
  await ensure("Equipment_Coverage__c", "Unique_Key__c", links);
  // Activate only after linking units so the existing flow maintains current-plan pointers.
  if (plans.length) {
    const drafts = await query(
      `SELECT Id FROM Coverage_Plan__c WHERE Id IN (${plans.map((p) => quote(p.Id)).join(",")}) AND Status__c='Draft'`
    );
    await write(
      "Coverage_Plan__c",
      "update",
      drafts.map((p) => ({ Id: p.Id, Status__c: "Active" }))
    );
  }
  const allEquipment = [...generatedEquipment, ...equipment];
  const skills = await ensure(
    "Skill__c",
    "Name",
    families.map((f) => ({
      Name: `${cfg.prefix} ${f}`,
      Description__c: `Sample ${f.toLowerCase()} service skill`,
      Is_Active__c: true
    }))
  );
  const caseRows = Array.from({ length: v.cases }, (_, i) => {
    const account = accounts[i % accounts.length],
      billing = i % 7 === 0,
      closed = i % 3 === 0;
    const regionalQueue = {
      Benelux: "Benelux_Technical",
      DACH: "DACH_Technical",
      Nordics: "Nordics_Technical",
      "Southern Europe": "Southern_Europe_Technical",
      "UK & Ireland": "UK_Ireland_Technical"
    }[account.Region__c];
    const unit = allEquipment.find((e) => e.Account__c === account.Id);
    return {
      Subject: key("CASE", i),
      Description: billing
        ? "Invoice line clarification requested by site purchasing."
        : `${families[i % 4]} service request: record readings and inspect reported intermittent operation.`,
      AccountId: account.Id,
      RecordTypeId: context.rt[billing ? "Billing" : "Technical"],
      OwnerId: context.queues[billing ? "Billing" : regionalQueue],
      Region__c: account.Region__c,
      Origin: i % 2 ? "Email" : "Web",
      Priority: ["Low", "Medium", "High"][Math.floor(i / 3) % 3],
      Status: closed ? "Closed" : "New",
      Closure_Reason__c: closed ? "Resolved" : undefined,
      Estimated_Effort_Hours__c:
        i % 11 === 0 ? undefined : [1.5, 3, 6, 12, 20][i % 5],
      Equipment__c: !billing ? unit?.Id : undefined,
      Invoice_Reference__c: billing ? key("INVOICE", i) : undefined
    };
  });
  const cases = await ensure("Case", "Subject", caseRows);
  // On-create closure has no ContactId/SuppliedEmail, so feedback has no recipient.
  // Linking later does not transition IsClosed and therefore does not send feedback.
  const caseState = await query(
    `SELECT Id,ContactId FROM Case WHERE Subject LIKE ${quote(`${cfg.prefix}-CASE-%`)}`
  );
  const linked = new Map(caseState.map((r) => [r.Id, r.ContactId]));
  await write(
    "Case",
    "update",
    cases
      .filter((r) => !linked.get(r.Id))
      .map((r) => ({
        Id: r.Id,
        ContactId: contacts.find((p) => p.AccountId === r.AccountId).Id
      }))
  );
  await ensure(
    "Case_Skill__c",
    "Unique_Key__c",
    cases
      .filter((_, i) => i % 7 !== 0)
      .map((r, i) => ({
        Unique_Key__c: `${r.Id}_${skills[i % skills.length].Id}`,
        Case__c: r.Id,
        Skill__c: skills[i % skills.length].Id
      }))
  );
  const schedulable = cfg.engineers
    .map((e) => e.resolved)
    .filter(
      (e) => e.IsActive && e.Is_Scheduled__c && e.Daily_Working_Hours__c > 0
    );
  demand(
    schedulable.length,
    "At least one active, scheduled engineer is required for capacity demonstrations"
  );
  const assignmentCandidates = cases
    .filter((r, i) => i % 7 !== 0 && i % 3 !== 0 && r.Estimated_Effort_Hours__c)
    .slice(0, 12);
  for (const [i, item] of assignmentCandidates.entries()) {
    const current = await one(
      `SELECT Id,OwnerId,IsClosed FROM Case WHERE Id=${quote(item.Id)}`
    );
    if (!current.IsClosed && current.OwnerId === item.OwnerId)
      await write("Case", "update", [
        { Id: item.Id, OwnerId: schedulable[i % schedulable.length].Id }
      ]);
  }
  const articles = await ensure(
    "Knowledge__kav",
    "UrlName",
    cfg.articles.map((a) => ({
      Title: a.title,
      UrlName: `${cfg.prefix.toLowerCase()}-${a.slug}`,
      Language: "en_US",
      Article_Body__c: `<p>${a.body}</p>`
    }))
  );
  for (const article of articles) {
    const current = await one(
      `SELECT Id,PublishStatus FROM Knowledge__kav WHERE Id=${quote(article.Id)}`
    );
    if (current.PublishStatus === "Draft")
      await c.request({
        method: "PATCH",
        url: `/services/data/v${cfg.apiVersion}/knowledgeManagement/articleVersions/masterVersions/${article.Id}`,
        body: JSON.stringify({ publishStatus: "Online" })
      });
  }
  summary.warnings.push(
    "Knowledge publication is checked; data-library indexing is asynchronous and requires a retrieval demo after indexing completes."
  );
}
async function verify() {
  const checks = [];
  const check = (name, pass, detail) => {
    checks.push({ name, pass, detail });
    console.log(`${pass ? "PASS" : "FAIL"} ${name}: ${detail}`);
  };
  const accounts = await query(
    `SELECT Id,Region__c FROM Account WHERE AccountNumber LIKE ${quote(`${cfg.prefix}-ACCOUNT-%`)}`
  );
  const ids = accounts.map((r) => quote(r.Id)).join(",");
  check(
    "Accounts and regions",
    accounts.length >= cfg.volumes.accounts &&
      new Set(accounts.map((r) => r.Region__c)).size >= 3,
    `${accounts.length} accounts`
  );
  demand(ids.length, "No sample accounts loaded");
  const contacts = await query(
    `SELECT Id,AccountId,Email FROM Contact WHERE AccountId IN (${ids}) AND LastName LIKE ${quote(`${cfg.prefix}-CONTACT-%`)}`
  );
  check(
    "Contacts",
    contacts.length >= cfg.volumes.contacts &&
      accounts.every(
        (a) => contacts.filter((p) => p.AccountId === a.Id).length >= 2
      ),
    `${contacts.length}; minimum two per account`
  );
  const products = await query(
    `SELECT Id FROM Product2 WHERE ProductCode LIKE ${quote(`${cfg.prefix}-MODEL-%`)} AND IsActive=true`
  );
  const prices = products.length
    ? await query(
        `SELECT Product2Id FROM PricebookEntry WHERE Product2Id IN (${products.map((r) => quote(r.Id)).join(",")}) AND Pricebook2.IsStandard=true AND IsActive=true AND UnitPrice>0`
      )
    : [];
  check(
    "Products and prices",
    products.length >= cfg.volumes.products &&
      new Set(prices.map((r) => r.Product2Id)).size === products.length,
    `${products.length} products, ${prices.length} prices`
  );
  const equipment = await query(
    `SELECT Id,Account__c,Coverage_Plan_Count__c FROM Equipment__c WHERE Account__c IN (${ids})`
  );
  check(
    "Equipment",
    equipment.length >= cfg.volumes.equipment &&
      equipment.some((e) => e.Coverage_Plan_Count__c === 0) &&
      new Set(
        accounts.map(
          (a) => equipment.filter((e) => e.Account__c === a.Id).length
        )
      ).size > 1,
    `${equipment.length}; uneven distribution and uncovered units required`
  );
  const plans = await query(
    `SELECT Id,Status__c,End_Date__c,Units_Covered__c FROM Coverage_Plan__c WHERE Account__c IN (${ids})`
  );
  check(
    "Coverage",
    plans.length >= cfg.volumes.plans &&
      plans.some((p) => p.Status__c === "Active" && p.End_Date__c < today) &&
      plans.some(
        (p) =>
          p.Status__c === "Active" &&
          p.End_Date__c >= today &&
          p.End_Date__c <= date(30)
      ) &&
      plans.some((p) => p.Status__c === "Active" && p.End_Date__c > date(30)) &&
      plans.some((p) => p.Units_Covered__c > 1),
    `${plans.length}; expired, expiring, active and multi-unit`
  );
  const opportunities = await query(
    `SELECT Id,StageName,CreatedDate,Discount_Percent__c FROM Opportunity WHERE Name LIKE ${quote(`${cfg.prefix}-DEAL-%`)}`
  );
  check(
    "Opportunity spread",
    opportunities.length >= cfg.volumes.opportunities &&
      new Set(opportunities.map((r) => r.StageName)).size === 6 &&
      new Set(opportunities.map((r) => r.CreatedDate.slice(0, 10))).size >= 5 &&
      new Set(opportunities.map((r) => r.Discount_Percent__c)).size >= 4,
    `${opportunities.length}; six stages, varied ages and discounts`
  );
  const pending = opportunities.length
    ? await query(
        `SELECT Id FROM ProcessInstance WHERE Status='Pending' AND TargetObjectId IN (${opportunities.map((r) => quote(r.Id)).join(",")})`
      )
    : [];
  check(
    "Real pending approval",
    pending.length >= 2,
    `${pending.length} pending ProcessInstances`
  );
  const cases = await query(
    `SELECT Id,AccountId,ContactId,Equipment__r.Account__c,IsClosed,Origin,Region__c,Estimated_Effort_Hours__c FROM Case WHERE Subject LIKE ${quote(`${cfg.prefix}-CASE-%`)}`
  );
  check(
    "Case spread and relationships",
    cases.length >= cfg.volumes.cases &&
      cases.some((r) => r.IsClosed) &&
      cases.some((r) => !r.IsClosed) &&
      new Set(cases.map((r) => r.Origin)).size >= 2 &&
      new Set(cases.map((r) => r.Region__c)).size >= 3 &&
      new Set(cases.map((r) => r.Estimated_Effort_Hours__c)).size >= 4 &&
      cases.every(
        (r) =>
          contacts.some(
            (p) => p.Id === r.ContactId && p.AccountId === r.AccountId
          ) &&
          (!r.Equipment__r || r.Equipment__r.Account__c === r.AccountId)
      ),
    `${cases.length} cases`
  );
  const work = cases.length
    ? await query(
        `SELECT Id FROM Case_to_Capacity_Mapping__c WHERE Case__c IN (${cases.map((r) => quote(r.Id)).join(",")})`
      )
    : [];
  check(
    "Capacity demonstration",
    work.length > 0,
    `${work.length} work segments generated by the scheduling engine`
  );
  const engineers = cfg.engineers.map((e) => e.resolved);
  check(
    "Engineers",
    engineers.length >= 8 &&
      engineers.every(Boolean) &&
      new Set(engineers.map((e) => e.Daily_Working_Hours__c)).size > 1 &&
      engineers.some((e) => e.Daily_Working_Hours__c < 8) &&
      engineers.some((e) => !e.Is_Scheduled__c),
    `${engineers.length} users; inactive users preserved`
  );
  const articles = await query(
    `SELECT Id FROM Knowledge__kav WHERE PublishStatus='Online' AND Language='en_US' AND UrlName LIKE ${quote(`${cfg.prefix.toLowerCase()}-%`)}`
  );
  check(
    "Published Knowledge",
    articles.length >= 10,
    `${articles.length} published articles; index readiness is separate`
  );
  summary.checks = checks;
  demand(
    checks.every((r) => r.pass),
    "Seed acceptance checks failed; review the report before proceeding"
  );
}
(async () => {
  const org = await Org.create({ aliasOrUsername: cfg.targetOrg });
  c = org.getConnection(cfg.apiVersion);
  today = new Intl.DateTimeFormat("en-CA", {
    timeZone: "Europe/Brussels",
    year: "numeric",
    month: "2-digit",
    day: "2-digit"
  }).format(new Date());
  const context = await preflight();
  if (modes[0] === "--check") {
    console.log("Read-only prerequisites passed. No records changed.");
    return;
  }
  if (modes[0] === "--apply") await load(context);
  await verify();
})()
  .catch((error) => {
    summary.error = error.message;
    console.error(error.message);
    process.exitCode = 1;
  })
  .finally(() => {
    if (orgId) {
      const dir = path.resolve(".sf", "seed");
      fs.mkdirSync(dir, { recursive: true });
      const file = path.join(dir, `${orgId}-${modes[0].slice(2)}.json`);
      fs.writeFileSync(
        file,
        JSON.stringify(
          { orgId, mode: modes[0], referenceDate: today, ...summary },
          null,
          2
        )
      );
      console.log(`Report: ${file}`);
    }
  });

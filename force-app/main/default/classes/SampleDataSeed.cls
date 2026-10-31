public class SampleDataSeed {
    /*
     * HES Appendix B sample data seed (Brief Deliverable #3).
     *
     * Rebuilds the demo data set in HES-DEV from any state: purges the seeded
     * objects, resets Engineers 1-8 in place, inserts the data and verifies it.
     *
     * Run:
     *   sf apex run --file scripts/apex/seed_sample_data.apex --target-org HES-DEV
     *
     * The script never deletes users, never creates duplicate engineers, never
     * sends email and never creates Leads or Knowledge duplicates.
     */

    // ------------------------------------------------------------------ config
    private final List<String> REGIONS = new List<String>{
        'Benelux', 'Nordics', 'DACH', 'UK & Ireland', 'Southern Europe'
    };
    private final List<String> REGION_QUEUES = new List<String>{
        'Benelux_Technical', 'Nordics_Technical', 'DACH_Technical',
        'UK_Ireland_Technical', 'Southern_Europe_Technical'
    };
    private final List<String> ENGINEER_USERNAMES = new List<String>{
        'engr1.hes@example.com', 'engr2.hes@example.com', 'engr3.hes@example.com',
        'engr4.hes@example.com', 'engr5.hes@example.com', 'engr6.hes@example.com',
        'engr7.hes@example.com', 'engr8.hes@example.com'
    };
    private final List<Decimal> ENGINEER_HOURS = new List<Decimal>{
        8, 7, 6, 8, 7, 6, 8, 7
    };
    private final String VALID_EMAIL = 'raisulkayesofficial@gmail.com';
    private final String ENGINEER_ONE_EMAIL = 'raisulkayesofficial+engineer@gmail.com';
    private final Date TODAY = Date.today();

    private Map<String, Id> queueByRegion = new Map<String, Id>();
    private Id billingQueueId;
    private List<User> engineers = new List<User>();
    private List<Skill__c> skills = new List<Skill__c>();
    private Id technicalRtId;
    private Id billingRtId;
    private Id pricebookId;

    private List<Account> accounts = new List<Account>();
    private List<Contact> contacts = new List<Contact>();
    private List<Product2> products = new List<Product2>();
    private List<Equipment__c> equipment = new List<Equipment__c>();
    private List<Case> cases = new List<Case>();

    // ------------------------------------------------------------------- entry
    public void run() {
        log('HES sample data seed starting');
        preflight();
        purge();
        verifyEmpty();
        resetEngineers();
        insertAccounts();
        insertContacts();
        insertProducts();
        insertEquipment();
        insertCoverage();
        insertOpportunities();
        patchPostWinEquipment();
        insertCases();
        assignCases();
        seedHistoricalWork();
        verifyKnowledge();
        verifySeed();
        log('SEED COMPLETE');
    }

    // --------------------------------------------------------------- preflight
    private void preflight() {
        log('Preflight');
        if (!FeatureManagement.checkPermission('Bypass_Validation_Rules')) {
            fail('The running user lacks the Bypass_Validation_Rules custom permission. Assign HES Data Load Bypass first.');
        }

        Savepoint sp = Database.setSavepoint();
        Account probe = new Account(Name = 'SEED AUDIT PROBE');
        probe.put('CreatedDate', System.now().addDays(-1));
        Database.SaveResult probeResult = Database.insert(probe, false);
        Boolean auditAllowed = probeResult.isSuccess();
        Database.rollback(sp);
        if (!auditAllowed) {
            fail('The running user cannot set CreatedDate. Tick "Set Audit Fields upon Record Creation" on HES Data Load Bypass.');
        }

        Map<String, User> byUsername = new Map<String, User>();
        for (User u : [SELECT Id, Name, Username, IsActive, Email, Alias,
                              Daily_Working_Hours__c, Is_Scheduled__c, TimeZoneSidKey
                       FROM User WHERE Username IN :ENGINEER_USERNAMES]) {
            byUsername.put(u.Username, u);
        }
        for (String username : ENGINEER_USERNAMES) {
            if (!byUsername.containsKey(username)) {
                fail('Missing engineer user ' + username + '. Create the eight engineer users before seeding.');
            }
            engineers.add(byUsername.get(username));
        }

        for (Group q : [SELECT Id, DeveloperName FROM Group
                        WHERE Type = 'Queue' AND DeveloperName IN :REGION_QUEUES]) {
            queueByRegion.put(q.DeveloperName, q.Id);
        }
        if (queueByRegion.size() != 5) {
            fail('Expected five regional technical queues, found ' + queueByRegion.size() + '.');
        }
        List<Group> billing = [SELECT Id FROM Group WHERE Type = 'Queue' AND DeveloperName = 'Billing'];
        if (billing.isEmpty()) {
            fail('The Billing queue is missing.');
        }
        billingQueueId = billing[0].Id;

        skills = [SELECT Id, Name FROM Skill__c ORDER BY Name];
        if (skills.size() < 4) {
            fail('Expected at least four skills, found ' + skills.size() + '.');
        }

        for (RecordType rt : [SELECT Id, DeveloperName FROM RecordType WHERE SObjectType = 'Case']) {
            if (rt.DeveloperName == 'Technical') { technicalRtId = rt.Id; }
            if (rt.DeveloperName == 'Billing') { billingRtId = rt.Id; }
        }
        if (technicalRtId == null || billingRtId == null) {
            fail('Case record types Technical and Billing are required.');
        }

        List<Pricebook2> standard = [SELECT Id FROM Pricebook2 WHERE IsStandard = true LIMIT 1];
        if (standard.isEmpty()) {
            fail('The standard price book is missing.');
        }
        pricebookId = standard[0].Id;
        log('Preflight passed');
    }

    // ------------------------------------------------------------------- purge
    private void purge() {
        log('Purging seeded objects');
        delete [SELECT Id FROM Case_to_Capacity_Mapping__c];
        delete [SELECT Id FROM Capacity__c];
        delete [SELECT Id FROM Case_Skill__c];
        delete [SELECT Id FROM Case];
        delete [SELECT Id FROM Equipment_Coverage__c];
        delete [SELECT Id FROM Coverage_Plan__c];
        delete [SELECT Id FROM Equipment__c];
        delete [SELECT Id FROM OpportunityLineItem];
        delete [SELECT Id FROM Opportunity];
        delete [SELECT Id FROM Contact];
        delete [SELECT Id FROM Account];
        delete [SELECT Id FROM PricebookEntry];
        delete [SELECT Id FROM Product2];
    }

    private void verifyEmpty() {
        assertCount('Account', [SELECT COUNT() FROM Account], 0);
        assertCount('Contact', [SELECT COUNT() FROM Contact], 0);
        assertCount('Product2', [SELECT COUNT() FROM Product2], 0);
        assertCount('Equipment__c', [SELECT COUNT() FROM Equipment__c], 0);
        assertCount('Coverage_Plan__c', [SELECT COUNT() FROM Coverage_Plan__c], 0);
        assertCount('Equipment_Coverage__c', [SELECT COUNT() FROM Equipment_Coverage__c], 0);
        assertCount('Opportunity', [SELECT COUNT() FROM Opportunity], 0);
        assertCount('OpportunityLineItem', [SELECT COUNT() FROM OpportunityLineItem], 0);
        assertCount('Case', [SELECT COUNT() FROM Case], 0);
        assertCount('Case_Skill__c', [SELECT COUNT() FROM Case_Skill__c], 0);
        assertCount('Capacity__c', [SELECT COUNT() FROM Capacity__c], 0);
        assertCount('Case_to_Capacity_Mapping__c', [SELECT COUNT() FROM Case_to_Capacity_Mapping__c], 0);
        log('Purge verified empty');
    }

    // --------------------------------------------------------------- engineers
    private void resetEngineers() {
        log('Resetting engineers in place');
        for (Integer i = 0; i < engineers.size(); i++) {
            User u = engineers[i];
            u.FirstName = 'Engineer';
            u.LastName = String.valueOf(i + 1);
            u.Alias = 'engr' + (i + 1);
            u.Email = (i == 0) ? ENGINEER_ONE_EMAIL : VALID_EMAIL;
            u.TimeZoneSidKey = 'Europe/Brussels';
            u.LocaleSidKey = 'en_US';
            u.LanguageLocaleKey = 'en_US';
            u.EmailEncodingKey = 'UTF-8';
            u.Daily_Working_Hours__c = ENGINEER_HOURS[i];
            u.Is_Scheduled__c = (i != 7);
        }
        update engineers;
        log('Eight engineers reset; active flags preserved');
    }

    // ---------------------------------------------------------------- accounts
    private void insertAccounts() {
        List<String> names = new List<String>{
            'Rotterdam Cold Storage', 'Antwerp Food Logistics', 'Ghent Precision Parts',
            'Eindhoven Data Cooling', 'Brussels Pharma Cold Chain',
            'Nordic Cold Store', 'Oslo Marine Systems', 'Helsinki Process Air',
            'Copenhagen Food Processing', 'Stockholm District Cooling',
            'Rheinland Kaelteanlagen', 'Munich Precision Air', 'Zurich Pharma Services',
            'Vienna Food Systems', 'Stuttgart Industrial Cooling',
            'Clyde Cooling Services', 'Midlands Food Group', 'Dublin Data Centres',
            'Bristol Process Air', 'Leeds Cold Logistics',
            'Barcelona Cold Chain', 'Milan Precision Cooling', 'Lisbon Food Logistics',
            'Athens Marine Air', 'Madrid Pharma Storage'
        };
        List<String> cities = new List<String>{
            'Rotterdam', 'Antwerp', 'Ghent', 'Eindhoven', 'Brussels',
            'Stockholm', 'Oslo', 'Helsinki', 'Copenhagen', 'Stockholm',
            'Duesseldorf', 'Munich', 'Zurich', 'Vienna', 'Stuttgart',
            'Glasgow', 'Birmingham', 'Dublin', 'Bristol', 'Leeds',
            'Barcelona', 'Milan', 'Lisbon', 'Athens', 'Madrid'
        };
        List<String> countries = new List<String>{
            'Netherlands', 'Belgium', 'Belgium', 'Netherlands', 'Belgium',
            'Sweden', 'Norway', 'Finland', 'Denmark', 'Sweden',
            'Germany', 'Germany', 'Switzerland', 'Austria', 'Germany',
            'United Kingdom', 'United Kingdom', 'Ireland', 'United Kingdom', 'United Kingdom',
            'Spain', 'Italy', 'Portugal', 'Greece', 'Spain'
        };
        List<String> postcodes = new List<String>{
            '3011 AB', '2000', '9000', '5611 AB', '1000',
            '111 20', '0150', '00100', '1050', '113 21',
            '40213', '80331', '8001', '1010', '70173',
            'G1 1AA', 'B1 1AA', 'D01 F5P2', 'BS1 1AA', 'LS1 1AA',
            '08001', '20121', '1000-001', '105 57', '28001'
        };
        List<String> phones = new List<String>{
            '+31 10 200 1100', '+32 3 200 1200', '+32 9 200 1300', '+31 40 200 1400', '+32 2 200 1500',
            '+46 8 200 1600', '+47 22 200 1700', '+358 9 200 1800', '+45 33 200 1900', '+46 8 200 2000',
            '+49 211 200 2100', '+49 89 200 2200', '+41 44 200 2300', '+43 1 200 2400', '+49 711 200 2500',
            '+44 141 200 2600', '+44 121 200 2700', '+353 1 200 2800', '+44 117 200 2900', '+44 113 200 3000',
            '+34 93 200 3100', '+39 02 200 3200', '+351 21 200 3300', '+30 210 200 3400', '+34 91 200 3500'
        };
        List<String> industries = new List<String>{
            'Food & Beverage', 'Transportation', 'Machinery', 'Technology', 'Biotechnology',
            'Food & Beverage', 'Machinery', 'Manufacturing', 'Food & Beverage', 'Utilities',
            'Machinery', 'Manufacturing', 'Biotechnology', 'Food & Beverage', 'Manufacturing',
            'Engineering', 'Food & Beverage', 'Technology', 'Manufacturing', 'Transportation',
            'Transportation', 'Machinery', 'Food & Beverage', 'Shipping', 'Healthcare'
        };
        List<String> slas = new List<String>{'Gold', 'Silver', 'Platinum', 'Bronze'};

        for (Integer i = 0; i < 25; i++) {
            Integer regionIndex = i / 5;
            Account a = new Account(
                Name = names[i],
                Region__c = REGIONS[regionIndex],
                BillingStreet = (i + 1) + ' Industrial Way',
                BillingCity = cities[i],
                BillingPostalCode = postcodes[i],
                BillingCountry = countries[i],
                Phone = phones[i],
                Website = 'https://www.' + names[i].toLowerCase().replace(' ', '').replace('&', 'and') + '.example.com',
                Industry = industries[i],
                Type = 'Customer',
                Rating = (Math.mod(i, 3) == 0) ? 'Hot' : ((Math.mod(i, 3) == 1) ? 'Warm' : 'Cold'),
                Active__c = 'Yes',
                SLA__c = slas[Math.mod(i, 4)],
                CustomerPriority__c = (Math.mod(i, 3) == 0) ? 'High' : ((Math.mod(i, 3) == 1) ? 'Medium' : 'Low'),
                NumberofLocations__c = 1 + Math.mod(i, 6),
                NumberOfEmployees = 80 + Math.mod(i * 37, 900),
                AnnualRevenue = 4000000 + Math.mod(i * 271000, 48000000),
                AccountSource = 'Trade Event',
                SLAExpirationDate__c = TODAY.addDays(120 + Math.mod(i * 13, 300)),
                SLASerialNumber__c = 'HES' + String.valueOf(100000 + i),
                Description = 'HES customer in the ' + REGIONS[regionIndex] + ' region.'
            );
            accounts.add(a);
        }
        insert accounts;
        log('Accounts inserted: ' + accounts.size());
    }

    // ---------------------------------------------------------------- contacts
    private void insertContacts() {
        List<String> firstNames = new List<String>{
            'Anna', 'Bram', 'Clara', 'Daan', 'Elif', 'Felix', 'Greta', 'Hugo', 'Ines', 'Jonas',
            'Katja', 'Lars', 'Marta', 'Niels', 'Olga', 'Pieter', 'Quentin', 'Rosa', 'Sven', 'Tessa'
        };
        List<String> lastNames = new List<String>{
            'Jansen', 'De Smet', 'Keller', 'Lindqvist', 'Novak', 'Dubois', 'Meier', 'Hansen',
            'Rossi', 'Garcia', 'Kowalski', 'Andersson', 'Peeters', 'Schmidt', 'Costa',
            'Murphy', 'O Neill', 'Bauer', 'Silva', 'Virtanen'
        };
        List<String> titles = new List<String>{
            'Plant Manager', 'Maintenance Supervisor', 'Facilities Coordinator',
            'Operations Director', 'Service Buyer', 'Engineering Lead'
        };
        List<String> departments = new List<String>{
            'Operations', 'Maintenance', 'Facilities', 'Procurement', 'Engineering'
        };
        List<String> levels = new List<String>{'Primary', 'Secondary', 'Tertiary'};

        Integer contactIndex = 0;
        for (Integer a = 0; a < accounts.size(); a++) {
            Integer count = (a < 10) ? 3 : 2;
            for (Integer c = 0; c < count; c++) {
                String first = firstNames[Math.mod(contactIndex, 20)];
                Integer lastIndex = Math.mod(contactIndex + (contactIndex / 20), 20);
                String last = lastNames[lastIndex];
                Contact person = new Contact(
                    AccountId = accounts[a].Id,
                    FirstName = first,
                    LastName = last,
                    Title = titles[Math.mod(contactIndex, titles.size())],
                    Department = departments[Math.mod(contactIndex, departments.size())],
                    Email = 'raisulkayesofficial+c' + String.valueOf(contactIndex + 1).leftPad(2, '0') + '@gmail.com',
                    Phone = accounts[a].Phone,
                    MailingStreet = accounts[a].BillingStreet,
                    MailingCity = accounts[a].BillingCity,
                    MailingPostalCode = accounts[a].BillingPostalCode,
                    MailingCountry = accounts[a].BillingCountry,
                    Level__c = (c == 0) ? 'Primary' : levels[Math.mod(c + 1, levels.size())],
                    Languages__c = (a < 5) ? 'Dutch, English' : ((a < 10) ? 'Swedish, English' : ((a < 15) ? 'German, English' : 'English')),
                    LeadSource = 'Trade Event',
                    Description = 'Primary contact for ' + accounts[a].Name + '.'
                );
                contacts.add(person);
                contactIndex++;
            }
        }
        insert contacts;
        log('Contacts inserted: ' + contacts.size());
    }

    // ---------------------------------------------------------------- products
    private void insertProducts() {
        List<String> names = new List<String>{
            'HES Chiller C-200', 'HES Chiller C-500', 'HES Compressor K-75', 'HES Compressor K-150',
            'HES Cooling Tower T-40', 'HES Air Dryer D-30', 'HES Air Dryer D-80', 'HES Heat Exchanger X-12'
        };
        List<String> codes = new List<String>{
            'HES-C200', 'HES-C500', 'HES-K75', 'HES-K150',
            'HES-T40', 'HES-D30', 'HES-D80', 'HES-X12'
        };
        List<String> families = new List<String>{
            'Chiller', 'Chiller', 'Compressor', 'Compressor',
            'Cooling Tower', 'Air Dryer', 'Air Dryer', 'Heat Exchanger'
        };
        List<Decimal> prices = new List<Decimal>{
            24500, 48900, 18750, 32400, 15600, 8900, 14200, 11750
        };

        for (Integer i = 0; i < 8; i++) {
            products.add(new Product2(
                Name = names[i],
                ProductCode = codes[i],
                IsActive = true,
                Description = 'HES ' + families[i] + ' sold and serviced across Europe.'
            ));
        }
        insert products;

        List<PricebookEntry> entries = new List<PricebookEntry>();
        for (Integer i = 0; i < products.size(); i++) {
            entries.add(new PricebookEntry(
                Pricebook2Id = pricebookId,
                Product2Id = products[i].Id,
                UnitPrice = prices[i],
                IsActive = true
            ));
        }
        insert entries;
        log('Products and price book entries inserted: ' + products.size());
    }

    private Decimal productPrice(Integer index) {
        List<Decimal> prices = new List<Decimal>{
            24500, 48900, 18750, 32400, 15600, 8900, 14200, 11750
        };
        return prices[index];
    }

    // --------------------------------------------------------------- equipment
    private void insertEquipment() {
        // Uneven distribution: 8 x 5, 5 x 5, 3 x 10, 2 x 5 (last account has 1).
        List<Integer> perAccount = new List<Integer>{
            8, 8, 8, 8, 8,
            5, 5, 5, 5, 5,
            3, 3, 3, 3, 3, 3, 3, 3, 3, 3,
            2, 2, 2, 2, 1
        };

        Integer serial = 0;
        for (Integer a = 0; a < perAccount.size(); a++) {
            for (Integer e = 0; e < perAccount[a]; e++) {
                Integer productIndex = Math.mod(serial, 8);
                Equipment__c unit = new Equipment__c(
                    Account__c = accounts[a].Id,
                    Product__c = products[productIndex].Id,
                    Serial_Number__c = 'HES-EQ-' + String.valueOf(serial + 1).leftPad(4, '0'),
                    Status__c = (Math.mod(serial, 11) == 10) ? 'Decommissioned' : 'Installed',
                    Installation_Date__c = TODAY.addDays(-1 * (120 + Math.mod(serial * 37, 1800))),
                    Site_Name__c = accounts[a].Name + ' Plant',
                    Site_Postcode__c = accounts[a].BillingPostalCode,
                    Site_Address__c = accounts[a].BillingStreet
                );
                equipment.add(unit);
                serial++;
            }
        }
        insert equipment;
        log('Equipment inserted: ' + equipment.size());
    }

    // ---------------------------------------------------------------- coverage
    private void insertCoverage() {
        // Account index, units and lifecycle for 22 manually seeded plans.
        List<Integer> planAccount = new List<Integer>();
        List<Integer> planUnits = new List<Integer>();
        for (Integer a = 0; a < 5; a++) {
            planAccount.add(a); planUnits.add(3);
            planAccount.add(a); planUnits.add(3);
            planAccount.add(a); planUnits.add(2);
        }
        for (Integer a = 5; a < 10; a++) {
            planAccount.add(a); planUnits.add(4);
        }
        planAccount.add(10); planUnits.add(3);
        planAccount.add(11); planUnits.add(2);

        Map<Integer, List<Equipment__c>> equipmentByAccount = new Map<Integer, List<Equipment__c>>();
        for (Integer a = 0; a < accounts.size(); a++) {
            equipmentByAccount.put(a, new List<Equipment__c>());
        }
        for (Equipment__c unit : equipment) {
            for (Integer a = 0; a < accounts.size(); a++) {
                if (unit.Account__c == accounts[a].Id) {
                    equipmentByAccount.get(a).add(unit);
                    break;
                }
            }
        }

        List<Coverage_Plan__c> plans = new List<Coverage_Plan__c>();
        List<String> levels = new List<String>{'Basic', 'Standard', 'Premium'};

        for (Integer p = 0; p < planAccount.size(); p++) {
            String status;
            Date startDate;
            Date endDate;
            if (p < 6) {
                status = 'Active';
                startDate = TODAY.addDays(-400);
                endDate = TODAY.addDays(-30 - (p * 5));
            } else if (p < 10) {
                status = 'Active';
                startDate = TODAY.addDays(-300);
                endDate = TODAY.addDays(7 + ((p - 6) * 5));
            } else if (p < 19) {
                status = 'Active';
                startDate = TODAY.addDays(-60 - p);
                endDate = TODAY.addDays(200 + (p * 3));
            } else {
                status = 'Cancelled';
                startDate = TODAY.addDays(-300);
                endDate = TODAY.addDays(60);
            }
            Coverage_Plan__c plan = new Coverage_Plan__c(
                Account__c = accounts[planAccount[p]].Id,
                Start_Date__c = startDate,
                End_Date__c = endDate,
                Service_Level__c = levels[Math.mod(p, 3)],
                Status__c = status
            );
            plan.put('CreatedDate', DateTime.newInstance(startDate, Time.newInstance(9, 0, 0, 0)));
            plans.add(plan);
        }
        insert plans;

        List<Equipment_Coverage__c> junctions = new List<Equipment_Coverage__c>();
        List<Integer> used = new List<Integer>();
        for (Integer a = 0; a < accounts.size(); a++) {
            used.add(0);
        }
        for (Integer p = 0; p < plans.size(); p++) {
            Integer accountIndex = planAccount[p];
            List<Equipment__c> pool = equipmentByAccount.get(accountIndex);
            Integer startIndex = used[accountIndex];
            Integer units = planUnits[p];
            for (Integer u = 0; u < units && (startIndex + u) < pool.size(); u++) {
                Equipment__c unit = pool[startIndex + u];
                junctions.add(new Equipment_Coverage__c(
                    Equipment__c = unit.Id,
                    Coverage_Plan__c = plans[p].Id,
                    Coverage_Start_Date__c = plans[p].Start_Date__c,
                    Coverage_End_Date__c = plans[p].End_Date__c
                ));
            }
            used[accountIndex] = startIndex + units;
        }
        insert junctions;
        log('Coverage plans inserted: ' + plans.size() + ', coverage links: ' + junctions.size());
    }

    // ------------------------------------------------------------ opportunities
    private void insertOpportunities() {
        List<String> stages = new List<String>();
        for (Integer i = 0; i < 6; i++) { stages.add('Qualification'); }
        for (Integer i = 0; i < 6; i++) { stages.add('Needs Analysis'); }
        for (Integer i = 0; i < 8; i++) { stages.add('Proposal/Price Quote'); }
        for (Integer i = 0; i < 6; i++) { stages.add('Negotiation/Review'); }
        for (Integer i = 0; i < 8; i++) { stages.add('Closed Won'); }
        for (Integer i = 0; i < 6; i++) { stages.add('Closed Lost'); }

        Map<Integer, Decimal> discountByIndex = new Map<Integer, Decimal>{
            6 => 0.18, 14 => 0.22, 23 => 0.25,
            16 => 0.20, 26 => 0.18, 29 => 0.22, 31 => 0.20,
            18 => 0.25, 25 => 0.20
        };
        Map<Integer, String> approvalByIndex = new Map<Integer, String>{
            6 => 'Pending', 14 => 'Pending', 23 => 'Pending',
            16 => 'Approved', 26 => 'Approved', 29 => 'Approved', 31 => 'Approved',
            18 => 'Rejected', 25 => 'Rejected'
        };
        List<String> types = new List<String>{
            'New Customer', 'Existing Customer - Upgrade',
            'Existing Customer - Replacement', 'Existing Customer - Downgrade'
        };
        List<String> sources = new List<String>{'Web', 'Trade Event', 'Phone Inquiry', 'Partner Referral'};

        List<Opportunity> opportunities = new List<Opportunity>();
        List<List<OpportunityLineItem>> linesByOpp = new List<List<OpportunityLineItem>>();
        List<Boolean> needsStageUpdate = new List<Boolean>();

        for (Integer i = 0; i < 40; i++) {
            String finalStage = stages[i];
            Boolean isClosed = (finalStage == 'Closed Won' || finalStage == 'Closed Lost');
            Boolean needsLinesFirst = (finalStage == 'Negotiation/Review' || finalStage == 'Closed Won');
            String insertStage = needsLinesFirst ? 'Proposal/Price Quote' : finalStage;

            Date createdDate;
            Date closeDate;
            if (isClosed) {
                closeDate = TODAY.addDays(-1 * (5 + Math.mod(i * 7, 50)));
                createdDate = closeDate.addDays(-1 * (20 + Math.mod(i, 30)));
            } else {
                closeDate = TODAY.addDays(10 + Math.mod(i * 11, 110));
                createdDate = TODAY.addDays(-1 * (10 + Math.mod(i * 13, 140)));
            }

            List<OpportunityLineItem> lines = new List<OpportunityLineItem>();
            Decimal amount = 0;
            for (Integer l = 0; l < 2; l++) {
                Integer productIndex = Math.mod(i * 2 + l, 8);
                Integer quantity = (finalStage == 'Closed Won') ? 1 : 1 + Math.mod(i + l, 3);
                Decimal price = productPrice(productIndex);
                Decimal total = price * quantity;
                amount += total;
                lines.add(new OpportunityLineItem(
                    Product2Id = products[productIndex].Id,
                    Quantity = quantity,
                    UnitPrice = price,
                    Description = 'Seed line ' + (l + 1)
                ));
            }

            Decimal discount = discountByIndex.containsKey(i) ? discountByIndex.get(i) : 0;
            String approval = approvalByIndex.containsKey(i) ? approvalByIndex.get(i) : 'Not Submitted';

            Opportunity opp = new Opportunity(
                AccountId = accounts[Math.mod(i, 25)].Id,
                Name = accounts[Math.mod(i, 25)].Name + ' - ' + types[Math.mod(i, 4)],
                Pricebook2Id = pricebookId,
                StageName = insertStage,
                CloseDate = closeDate,
                Amount = amount,
                Probability = stageProbability(finalStage),
                Discount_Percent__c = discount,
                Discount_Approval_Status__c = approval,
                Type = types[Math.mod(i, 4)],
                LeadSource = sources[Math.mod(i, 4)],
                DeliveryInstallationStatus__c = (finalStage == 'Closed Won') ? 'Completed'
                    : ((finalStage == 'Negotiation/Review') ? 'In progress' : 'Yet to begin'),
                NextStep = (isClosed) ? 'Closed' : 'Confirm site survey',
                Description = 'Seeded opportunity for the ' + REGIONS[Math.mod(i, 5)] + ' region.'
            );
            opp.put('CreatedDate', DateTime.newInstance(createdDate, Time.newInstance(10, 0, 0, 0)));

            if (approval == 'Pending') {
                opp.Approval_Submitted_On__c = System.now().addDays(-1 * (1 + Math.mod(i, 5)));
            } else if (approval == 'Approved' || approval == 'Rejected') {
                DateTime submitted = System.now().addDays(-1 * (8 + Math.mod(i, 20)));
                opp.Approval_Submitted_On__c = submitted;
                opp.Approval_Decided_On__c = submitted.addDays(1 + Math.mod(i, 6));
            }

            opportunities.add(opp);
            linesByOpp.add(lines);
            needsStageUpdate.add(needsLinesFirst);
        }

        insert opportunities;

        List<OpportunityLineItem> allLines = new List<OpportunityLineItem>();
        for (Integer i = 0; i < opportunities.size(); i++) {
            for (OpportunityLineItem line : linesByOpp[i]) {
                line.OpportunityId = opportunities[i].Id;
                allLines.add(line);
            }
        }
        insert allLines;

        List<Opportunity> stageUpdates = new List<Opportunity>();
        for (Integer i = 0; i < opportunities.size(); i++) {
            if (needsStageUpdate[i]) {
                stageUpdates.add(new Opportunity(Id = opportunities[i].Id, StageName = stages[i]));
            }
        }
        update stageUpdates;
        log('Opportunities inserted: ' + opportunities.size() + ', lines: ' + allLines.size());
    }

    private Decimal stageProbability(String stage) {
        if (stage == 'Qualification') { return 10; }
        if (stage == 'Needs Analysis') { return 25; }
        if (stage == 'Proposal/Price Quote') { return 50; }
        if (stage == 'Negotiation/Review') { return 75; }
        if (stage == 'Closed Won') { return 100; }
        return 0;
    }

    private void patchPostWinEquipment() {
        List<Equipment__c> created = [SELECT Id, Account__c FROM Equipment__c WHERE Serial_Number__c = null];
        Integer next = 105;
        for (Equipment__c unit : created) {
            Account owner = null;
            for (Account a : accounts) {
                if (a.Id == unit.Account__c) { owner = a; break; }
            }
            unit.Serial_Number__c = 'HES-EQ-' + String.valueOf(next).leftPad(4, '0');
            unit.Status__c = 'Installed';
            unit.Installation_Date__c = TODAY.addDays(-30);
            if (owner != null) {
                unit.Site_Name__c = owner.Name + ' Plant';
                unit.Site_Postcode__c = owner.BillingPostalCode;
                unit.Site_Address__c = owner.BillingStreet;
            }
            next++;
        }
        if (!created.isEmpty()) {
            update created;
        }
        log('Post-win equipment patched: ' + created.size());
    }

    // ------------------------------------------------------------------- cases
    private void insertCases() {
        List<String> statuses = new List<String>();
        List<Id> recordTypes = new List<Id>();
        for (Integer i = 0; i < 50; i++) { statuses.add('New'); recordTypes.add(technicalRtId); }
        for (Integer i = 0; i < 20; i++) { statuses.add('In Progress'); recordTypes.add(technicalRtId); }
        for (Integer i = 0; i < 20; i++) { statuses.add('Waiting on Customer'); recordTypes.add(technicalRtId); }
        for (Integer i = 0; i < 110; i++) { statuses.add('Closed'); recordTypes.add(technicalRtId); }
        for (Integer i = 0; i < 15; i++) { statuses.add('New'); recordTypes.add(billingRtId); }
        for (Integer i = 0; i < 10; i++) { statuses.add('In Review'); recordTypes.add(billingRtId); }
        for (Integer i = 0; i < 10; i++) { statuses.add('Waiting on Customer'); recordTypes.add(billingRtId); }
        for (Integer i = 0; i < 15; i++) { statuses.add('Closed'); recordTypes.add(billingRtId); }

        List<Decimal> efforts = new List<Decimal>{2, 4, 6, 8, 10, 12, 16, 24, 40, 60};
        Map<Integer, List<Contact>> contactsByAccount = new Map<Integer, List<Contact>>();
        Map<Integer, List<Equipment__c>> equipmentByAccount = new Map<Integer, List<Equipment__c>>();
        for (Integer a = 0; a < accounts.size(); a++) {
            contactsByAccount.put(a, new List<Contact>());
            equipmentByAccount.put(a, new List<Equipment__c>());
        }
        for (Contact person : contacts) {
            for (Integer a = 0; a < accounts.size(); a++) {
                if (person.AccountId == accounts[a].Id) { contactsByAccount.get(a).add(person); break; }
            }
        }
        for (Equipment__c unit : equipment) {
            for (Integer a = 0; a < accounts.size(); a++) {
                if (unit.Account__c == accounts[a].Id) { equipmentByAccount.get(a).add(unit); break; }
            }
        }

        Integer closedTechnical = 0;
        Integer closedBilling = 0;
        for (Integer i = 0; i < 250; i++) {
            Integer regionIndex = Math.mod(i, 5);
            Integer accountIndex = (regionIndex * 5) + Math.mod(i, 5);
            Account account = accounts[accountIndex];
            Boolean technical = (recordTypes[i] == technicalRtId);
            String status = statuses[i];
            Boolean closed = (status == 'Closed');
            Boolean junk = false;
            if (closed && technical) {
                junk = (Math.mod(closedTechnical, 11) == 0);
                closedTechnical++;
            } else if (closed) {
                junk = (Math.mod(closedBilling, 3) == 0);
                closedBilling++;
            }

            List<Contact> accountContacts = contactsByAccount.get(accountIndex);
            Contact person = accountContacts[Math.mod(i, accountContacts.size())];
            List<Equipment__c> accountUnits = equipmentByAccount.get(accountIndex);
            Equipment__c unit = accountUnits.isEmpty() ? null : accountUnits[Math.mod(i, accountUnits.size())];

            String origin = (Math.mod(i, 5) < 3) ? 'Email' : 'Web';
            String subject;
            String description;
            if (junk) {
                subject = 'Weekly newsletter: cooling industry round-up ' + (i + 1);
                description = 'Automated marketing newsletter sent to the support address.';
            } else if (technical) {
                subject = closed
                    ? 'Compressor service completed at ' + account.Name
                    : 'Compressor tripping at ' + account.Name;
                description = closed
                    ? 'Engineer attended site, replaced the pressure switch and confirmed normal operation.'
                    : 'Unit trips on start-up and shows a high pressure alarm. Requesting an engineer visit.';
            } else {
                subject = closed
                    ? 'Invoice query resolved for ' + account.Name
                    : 'Invoice query for service visit at ' + account.Name;
                description = 'Customer queried the labour hours on the last service invoice.';
            }

            Integer regionQueueIndex = regionIndex;
            Id ownerId;
            if (junk) {
                ownerId = null;
            } else if (technical) {
                ownerId = queueByRegion.get(REGION_QUEUES[regionQueueIndex]);
            } else {
                ownerId = billingQueueId;
            }

            Case c = new Case(
                RecordTypeId = recordTypes[i],
                AccountId = account.Id,
                Region__c = REGIONS[regionIndex],
                Origin = origin,
                Status = status,
                Priority = (Math.mod(i, 4) == 0) ? 'High' : ((Math.mod(i, 4) == 1) ? 'Medium' : 'Low'),
                Type = technical ? 'Mechanical' : 'Other',
                Subject = subject,
                Description = description
            );
            if (ownerId != null) { c.OwnerId = ownerId; }
            if (technical) {
                c.Estimated_Effort_Hours__c = efforts[Math.mod(i, efforts.size())];
                if (unit != null) { c.Equipment__c = unit.Id; }
            }
            if (closed) {
                Date closedDate = TODAY.addDays(-1 * (3 + Math.mod(i * 11, 120)));
                c.ClosedDate = closedDate;
                c.Closure_Reason__c = junk ? 'Junk' : 'Resolved';
                if (!junk) {
                    c.Reason = 'Breakdown';
                }
                c.put('CreatedDate', DateTime.newInstance(
                    closedDate.addDays(-1 * (30 + Math.mod(i, 30))), Time.newInstance(9, 0, 0, 0)));
            } else {
                c.put('CreatedDate', DateTime.newInstance(
                    TODAY.addDays(-1 * (1 + Math.mod(i * 7, 90))), Time.newInstance(9, 0, 0, 0)));
                c.ContactId = person.Id;
                c.SuppliedEmail = person.Email;
                c.SuppliedName = person.Name;
            }
            cases.add(c);
        }

        Database.DMLOptions dml = new Database.DMLOptions();
        dml.EmailHeader.triggerAutoResponseEmail = false;
        dml.EmailHeader.triggerOtherEmail = false;
        dml.EmailHeader.triggerUserEmail = false;
        dml.AssignmentRuleHeader.useDefaultRule = false;
        dml.optAllOrNone = true;

        Database.insert(cases, dml);
        log('Cases inserted: ' + cases.size());

        // Attach contacts to closed, non-junk cases now that the closure flow has run.
        List<Case> patch = new List<Case>();
        Integer index = 0;
        for (Case c : cases) {
            if (c.Status == 'Closed' && c.Closure_Reason__c == 'Resolved') {
                Integer regionIndex = Math.mod(index, 5);
                Integer accountIndex = (regionIndex * 5) + Math.mod(index, 5);
                List<Contact> accountContacts = contactsByAccount.get(accountIndex);
                Contact person = accountContacts[Math.mod(index, accountContacts.size())];
                patch.add(new Case(Id = c.Id, ContactId = person.Id, SuppliedEmail = person.Email, SuppliedName = person.Name));
            }
            index++;
        }
        if (!patch.isEmpty()) {
            Database.update(patch, dml);
        }
        log('Closed cases linked to contacts: ' + patch.size());

        List<Case_Skill__c> caseSkills = new List<Case_Skill__c>();
        for (Integer i = 0; i < cases.size(); i++) {
            if (cases[i].RecordTypeId != technicalRtId) { continue; }
            caseSkills.add(new Case_Skill__c(Case__c = cases[i].Id, Skill__c = skills[Math.mod(i, skills.size())].Id));
            if (Math.mod(i, 4) == 0) {
                caseSkills.add(new Case_Skill__c(Case__c = cases[i].Id, Skill__c = skills[Math.mod(i + 1, skills.size())].Id));
            }
        }
        insert caseSkills;
        log('Case skills inserted: ' + caseSkills.size());
    }

    // -------------------------------------------------------------- assignment
    private void assignCases() {
        List<Case> openTechnical = new List<Case>();
        for (Case c : cases) {
            if (c.RecordTypeId == technicalRtId && c.Status != 'Closed' && c.Closure_Reason__c == null) {
                openTechnical.add(c);
            }
        }

        List<Case> toEngineerOne = new List<Case>();
        List<Case> toEngineerEight = new List<Case>();
        Case unplaceable = null;
        for (Case c : openTechnical) {
            if (c.Estimated_Effort_Hours__c != null && c.Estimated_Effort_Hours__c > 100) { continue; }
            if (toEngineerOne.size() < 26) {
                toEngineerOne.add(new Case(Id = c.Id, OwnerId = engineers[0].Id));
            } else if (toEngineerEight.size() < 2) {
                toEngineerEight.add(new Case(Id = c.Id, OwnerId = engineers[7].Id));
            }
        }

        // One long case becomes unplaceable; assign it after the normal work.
        for (Case c : openTechnical) {
            if (c.Estimated_Effort_Hours__c != null && c.Estimated_Effort_Hours__c > 100) {
                unplaceable = new Case(Id = c.Id, OwnerId = engineers[0].Id, Estimated_Effort_Hours__c = 600);
                break;
            }
        }
        if (unplaceable == null) {
            Case seed = openTechnical[openTechnical.size() - 1];
            unplaceable = new Case(Id = seed.Id, OwnerId = engineers[0].Id, Estimated_Effort_Hours__c = 600);
        }

        Boolean engineerEightInactive = !engineers[7].IsActive;
        if (engineerEightInactive) {
            update new User(Id = engineers[7].Id, IsActive = true);
        }
        updateWithoutEmail(toEngineerOne);
        updateWithoutEmail(new List<Case>{ unplaceable });
        updateWithoutEmail(toEngineerEight);
        if (engineerEightInactive) {
            update new User(Id = engineers[7].Id, IsActive = false);
        }
        log('Assigned for scheduling: ' + toEngineerOne.size() + ' + 1 unplaceable to Engineer 1, ' + toEngineerEight.size() + ' to Engineer 8');
    }

    // ----------------------------------------------------------------- history
    private void seedHistoricalWork() {
        List<Case> closedTechnical = new List<Case>();
        for (Case c : cases) {
            if (c.RecordTypeId == technicalRtId && c.Status == 'Closed'
                && c.Closure_Reason__c == 'Resolved') {
                closedTechnical.add(c);
            }
        }
        List<Case> historical = new List<Case>();
        for (Integer i = 0; i < closedTechnical.size() && historical.size() < 45; i += 2) {
            historical.add(closedTechnical[i]);
        }
        if (historical.isEmpty()) {
            log('No historical cases to seed');
            return;
        }

        List<Case> owners = new List<Case>();
        for (Integer i = 0; i < historical.size(); i++) {
            owners.add(new Case(Id = historical[i].Id, OwnerId = engineers[Math.mod(i, 7)].Id));
        }

        // Inactive users cannot own cases, so re-activate Engineers 2-7 for the
        // ownership hand-over and put them back afterwards. Closed cases are
        // ignored by the scheduling service, so no plans are generated here.
        List<User> reactivateUsers = new List<User>();
        for (Integer i = 1; i < 7; i++) {
            if (!engineers[i].IsActive) {
                reactivateUsers.add(new User(Id = engineers[i].Id, IsActive = true));
            }
        }
        if (!reactivateUsers.isEmpty()) { update reactivateUsers; }
        updateWithoutEmail(owners);

        Map<String, Decimal> usedByKey = new Map<String, Decimal>();
        Map<String, Capacity__c> capacityByKey = new Map<String, Capacity__c>();
        List<Capacity__c> capacities = new List<Capacity__c>();
        List<Id> allocCaseIds = new List<Id>();
        List<String> allocKeys = new List<String>();
        List<Date> allocDays = new List<Date>();
        List<Decimal> allocHours = new List<Decimal>();
        Map<Id, Decimal> effortByCase = new Map<Id, Decimal>();
        Map<Id, Integer> engineerByCase = new Map<Id, Integer>();
        Map<Id, Date> closedByCase = new Map<Id, Date>();

        Set<Id> historicalIds = new Set<Id>();
        for (Case c : historical) {
            historicalIds.add(c.Id);
        }
        for (Case c : [SELECT Id, Estimated_Effort_Hours__c, ClosedDate, CreatedDate FROM Case WHERE Id IN :historicalIds]) {
            effortByCase.put(c.Id, c.Estimated_Effort_Hours__c == null ? 4 : c.Estimated_Effort_Hours__c);
            closedByCase.put(c.Id, c.ClosedDate.date());
        }

        for (Integer i = 0; i < historical.size(); i++) {
            Id caseId = historical[i].Id;
            Integer engineerIndex = Math.mod(i, 7);
            engineerByCase.put(caseId, engineerIndex);
            User engineer = engineers[engineerIndex];
            Decimal hours = ENGINEER_HOURS[engineerIndex];
            Decimal remaining = effortByCase.get(caseId);
            Date closeDate = closedByCase.get(caseId);
            Date createdDate = closeDate.addDays(-60);

            List<Date> days = new List<Date>();
            Date cursor = closeDate.addDays(-1);
            while (days.size() < 40 && cursor > createdDate) {
                if (isWorkingDay(cursor)) { days.add(0, cursor); }
                cursor = cursor.addDays(-1);
            }

            for (Date day : days) {
                if (remaining <= 0) { break; }
                String key = String.valueOf(engineer.Id) + '_' + String.valueOf(day);
                Decimal used = usedByKey.containsKey(key) ? usedByKey.get(key) : 0;
                Decimal free = hours - used;
                if (free <= 0) { continue; }
                Decimal take = Math.min(remaining, free);
                usedByKey.put(key, used + take);
                if (!capacityByKey.containsKey(key)) {
                    Capacity__c capacity = new Capacity__c(
                        Engineer__c = engineer.Id,
                        Capacity_Date__c = day,
                        Available_Hours__c = hours,
                        Unique_Key__c = key
                    );
                    capacityByKey.put(key, capacity);
                    capacities.add(capacity);
                }
                allocCaseIds.add(caseId);
                allocKeys.add(key);
                allocDays.add(day);
                allocHours.add(take);
                remaining -= take;
            }
        }

        insert capacities;

        List<Case_to_Capacity_Mapping__c> mappings = new List<Case_to_Capacity_Mapping__c>();
        for (Integer i = 0; i < allocCaseIds.size(); i++) {
            mappings.add(new Case_to_Capacity_Mapping__c(
                Case__c = allocCaseIds[i],
                Capacity__c = capacityByKey.get(allocKeys[i]).Id,
                Work_Date__c = allocDays[i],
                Planned_Hours__c = allocHours[i],
                Completed__c = true
            ));
        }
        insert mappings;

        List<Case> scheduled = new List<Case>();
        for (Case c : historical) {
            scheduled.add(new Case(Id = c.Id, Scheduling_Status__c = 'Scheduled', Needs_Replanning__c = false));
        }
        updateWithoutEmail(scheduled);

        // Cases owned by inactive users cannot be updated, so the engineers stay
        // active until every historical case update has been applied.
        List<User> deactivateUsers = new List<User>();
        for (Integer i = 1; i < 7; i++) {
            if (!engineers[i].IsActive) {
                deactivateUsers.add(new User(Id = engineers[i].Id, IsActive = false));
            }
        }
        if (!deactivateUsers.isEmpty()) { update deactivateUsers; }
        log('Historical work seeded: ' + capacities.size() + ' capacity rows, ' + mappings.size() + ' completed segments');
    }

    private Boolean isWorkingDay(Date d) {
        Integer dow = Math.mod(d.toStartOfWeek().daysBetween(d), 7);
        return dow != 0 && dow != 6;
    }

    // --------------------------------------------------------------- knowledge
    private void verifyKnowledge() {
        List<String> urlNames = new List<String>{
            'report-a-chiller-trip', 'find-equipment-serial', 'compressor-service-request',
            'air-dryer-symptoms', 'cooling-tower-visit', 'coverage-position',
            'coverage-renewal', 'case-follow-up', 'invoice-query', 'service-visit-information'
        };
        List<Knowledge__kav> articles = [
            SELECT Id, Title, UrlName, Summary
            FROM Knowledge__kav
            WHERE PublishStatus = 'Online' AND Language = 'en_US' AND UrlName IN :urlNames
        ];
        Set<String> found = new Set<String>();
        for (Knowledge__kav article : articles) {
            found.add(article.UrlName);
        }
        if (found.size() != 10) {
            log('WARNING: expected 10 online Knowledge articles, found ' + found.size());
        } else {
            log('Knowledge articles verified: 10 online, matched by UrlName');
        }
    }

    // ---------------------------------------------------------------- verify
    private void verifySeed() {
        log('Verifying seed');
        assertCount('Account', [SELECT COUNT() FROM Account], 25);
        assertCount('Contact', [SELECT COUNT() FROM Contact], 60);
        assertCount('Product2', [SELECT COUNT() FROM Product2], 8);
        assertCount('PricebookEntry', [SELECT COUNT() FROM PricebookEntry WHERE Pricebook2Id = :pricebookId], 8);
        assertCount('Equipment__c', [SELECT COUNT() FROM Equipment__c], 120);
        assertCount('Coverage_Plan__c', [SELECT COUNT() FROM Coverage_Plan__c], 30);
        assertCount('Opportunity', [SELECT COUNT() FROM Opportunity], 40);
        assertCount('OpportunityLineItem', [SELECT COUNT() FROM OpportunityLineItem], 80);
        assertCount('Case', [SELECT COUNT() FROM Case], 250);
        assertCount('Case_Skill__c', [SELECT COUNT() FROM Case_Skill__c], 250);

        List<AggregateResult> regions = [SELECT Region__c, COUNT(Id) total FROM Account GROUP BY Region__c];
        if (regions.size() != 5) {
            fail('Expected five account regions, found ' + regions.size());
        }
        for (AggregateResult region : regions) {
            if ((Integer) region.get('total') != 5) {
                fail('Expected five accounts per region, found ' + region.get('total') + ' for ' + region.get('Region__c'));
            }
        }

        List<AggregateResult> caseRegions = [SELECT Region__c, COUNT(Id) total FROM Case GROUP BY Region__c];
        if (caseRegions.size() != 5) {
            fail('Expected five case regions, found ' + caseRegions.size());
        }

        List<AggregateResult> coverage = [SELECT Coverage_Position__c position, COUNT(Id) total FROM Case GROUP BY Coverage_Position__c];
        Integer covered = 0;
        Integer expired = 0;
        Integer notCovered = 0;
        for (AggregateResult row : coverage) {
            String position = (String) row.get('position');
            Integer total = (Integer) row.get('total');
            if (position == 'Covered') { covered = total; }
            else if (position == 'Expired') { expired = total; }
            else { notCovered = total; }
        }
        if (covered == 0 || notCovered == 0) {
            fail('Coverage positions incomplete: covered=' + covered + ', not covered=' + notCovered);
        }
        log('Coverage positions: Covered ' + covered + ', Expired ' + expired + ', Not Covered ' + notCovered);

        List<AggregateResult> statuses = [SELECT Scheduling_Status__c status, COUNT(Id) total FROM Case GROUP BY Scheduling_Status__c];
        Integer scheduled = 0;
        Integer unplaceable = 0;
        Integer unscheduled = 0;
        for (AggregateResult row : statuses) {
            String status = (String) row.get('status');
            Integer total = (Integer) row.get('total');
            if (status == 'Scheduled') { scheduled = total; }
            else if (status == 'Unplaceable') { unplaceable = total; }
            else { unscheduled = total; }
        }
        if (scheduled < 40) { fail('Expected at least 40 scheduled cases, found ' + scheduled); }
        if (unplaceable != 1) { fail('Expected exactly one unplaceable case, found ' + unplaceable); }
        log('Scheduling status: Scheduled ' + scheduled + ', Unplaceable ' + unplaceable + ', Unscheduled ' + unscheduled);

        for (Case c : [SELECT Id, Estimated_Effort_Hours__c, Total_Planned_Hours__c
                       FROM Case WHERE Scheduling_Status__c = 'Scheduled']) {
            if (c.Total_Planned_Hours__c != c.Estimated_Effort_Hours__c) {
                fail('Planned hours do not reconcile on case ' + c.Id);
            }
        }

        List<AggregateResult> approvals = [SELECT Discount_Approval_Status__c status, COUNT(Id) total FROM Opportunity GROUP BY Discount_Approval_Status__c];
        Integer pending = 0;
        for (AggregateResult row : approvals) {
            if ((String) row.get('status') == 'Pending') {
                pending = (Integer) row.get('total');
            }
        }
        if (pending != 3) { fail('Expected three pending approvals, found ' + pending); }

        Integer engineerCount = [SELECT COUNT() FROM User WHERE Username IN :ENGINEER_USERNAMES];
        if (engineerCount != 8) { fail('Expected eight engineer users, found ' + engineerCount); }
        Integer activeEngineers = [SELECT COUNT() FROM User WHERE Username IN :ENGINEER_USERNAMES AND IsActive = true];
        if (activeEngineers != 1) { fail('Expected exactly one active engineer, found ' + activeEngineers); }

        Set<Id> caseIds = new Set<Id>();
        for (Case c : cases) {
            caseIds.add(c.Id);
        }
        Integer emails = [SELECT COUNT() FROM EmailMessage WHERE ParentId IN :caseIds];
        if (emails != 0) { fail('Seed sent ' + emails + ' case emails; expected none.'); }

        log('Verification passed');
    }

    // ------------------------------------------------------------------ utils
    private void log(String message) {
        System.debug('SEED> ' + message);
    }

    private void updateWithoutEmail(List<SObject> records) {
        if (records.isEmpty()) { return; }
        Database.DMLOptions options = new Database.DMLOptions();
        options.EmailHeader.triggerAutoResponseEmail = false;
        options.EmailHeader.triggerOtherEmail = false;
        options.EmailHeader.triggerUserEmail = false;
        options.optAllOrNone = true;
        Database.update(records, options);
    }

    private void fail(String message) {
        System.assert(false, 'SEED FATAL: ' + message);
    }

    private void assertCount(String label, Integer actual, Integer expected) {
        if (actual != expected) {
            fail(label + ' count is ' + actual + ', expected ' + expected);
        }
    }
}
import psycopg2
import random
from faker import Faker
from datetime import date, timedelta, datetime
import math
import os

fake = Faker('en_IN')
random.seed(42)

# ── DB CONNECTION ──────────────────────────────────────────────
conn = psycopg2.connect(
    dbname="finsight_db",
    user="postgres",
    password=os.environ.get("PGPASSWORD", ""),
    host="localhost",
    port="5432"
)
cur = conn.cursor()
cur.execute("SET search_path TO bankos;")

# ── REFERENCE DATA ─────────────────────────────────────────────
CITIES = {
    "Mumbai": ("Maharashtra", 1), "Delhi": ("Delhi", 1),
    "Bangalore": ("Karnataka", 1), "Chennai": ("Tamil Nadu", 1),
    "Hyderabad": ("Telangana", 1), "Kolkata": ("West Bengal", 1),
    "Pune": ("Maharashtra", 2), "Ahmedabad": ("Gujarat", 2),
    "Jaipur": ("Rajasthan", 2), "Lucknow": ("Uttar Pradesh", 2),
    "Surat": ("Gujarat", 2), "Nagpur": ("Maharashtra", 2),
    "Indore": ("Madhya Pradesh", 2), "Bhopal": ("Madhya Pradesh", 2),
    "Coimbatore": ("Tamil Nadu", 2), "Vadodara": ("Gujarat", 2),
    "Patna": ("Bihar", 3), "Ranchi": ("Jharkhand", 3),
    "Mysore": ("Karnataka", 3), "Jodhpur": ("Rajasthan", 3),
    "Raipur": ("Chhattisgarh", 3), "Agra": ("Uttar Pradesh", 3),
    "Varanasi": ("Uttar Pradesh", 3), "Dehradun": ("Uttarakhand", 3)
}

MCC_PROFILES = {
    "luxury":       [("5812", "Fine Dining"), ("5999", "Luxury Retail"),
                     ("7011", "Hotels & Resorts"), ("4511", "Airlines"),
                     ("5944", "Jewelry Stores")],
    "essential":    [("5411", "Grocery Stores"), ("5541", "Fuel Stations"),
                     ("5912", "Pharmacies"), ("5311", "Department Stores"),
                     ("5331", "Variety Stores")],
    "utility":      [("4900", "Utilities"), ("4814", "Telecom"),
                     ("4899", "Cable & OTT"), ("7372", "Software Subscriptions")],
    "travel":       [("4111", "Local Transport"), ("4121", "Taxi & Cab"),
                     ("4411", "Cruise Lines"), ("7512", "Car Rentals")],
    "healthcare":   [("8011", "Doctors"), ("8049", "Hospitals"),
                     ("5047", "Medical Supplies")],
    "cash_advance": [("6010", "ATM Cash Advance"), ("6011", "Cash Disbursement")],
    "risk":         [("7995", "Online Gambling"), ("5732", "Electronics Stores"),
                     ("6051", "Money Transfer")]
}

ASSETS = [
    ("Reliance Industries", "equity"), ("HDFC Bank", "equity"),
    ("Infosys", "equity"), ("TCS", "equity"), ("ICICI Bank", "equity"),
    ("Axis Bank", "equity"), ("Wipro", "equity"), ("SBI", "equity"),
    ("Nifty 50 Index Fund", "mutual_fund"), ("Parag Parikh Flexi Cap", "mutual_fund"),
    ("Mirae Asset Large Cap", "mutual_fund"), ("SBI Small Cap Fund", "mutual_fund"),
    ("HDFC Mid Cap Fund", "mutual_fund"), ("Nifty BeES", "etf"),
    ("Gold ETF", "etf"), ("Government Bond 2031", "bond"),
    ("RBI Floating Rate Bond", "bond"), ("SBI FD 3Y", "fd"),
    ("HDFC FD 5Y", "fd")
]

OCCUPATION_TYPES = ['salaried', 'self_employed', 'business_owner', 'retired', 'student']

# ── HELPER FUNCTIONS ───────────────────────────────────────────
def random_date(start, end):
    return start + timedelta(days=random.randint(0, (end - start).days))

def assign_profile():
    r = random.random()
    if r < 0.60: return 'stable'
    elif r < 0.85: return 'mild_stress'
    elif r < 0.95: return 'distressed'
    else: return 'sophisticated'

def get_credit_limit(occupation, initial_deposit):
    base = initial_deposit * random.uniform(1.5, 3.0)
    if occupation == 'business_owner': base *= 1.5
    elif occupation == 'salaried': base *= 1.2
    elif occupation == 'student': base *= 0.4
    return round(min(max(base, 10000), 500000), -3)

def get_stated_income(occupation):
    ranges = {
        'salaried':       (300000, 2000000),
        'self_employed':  (200000, 1500000),
        'business_owner': (500000, 5000000),
        'retired':        (100000, 600000),
        'student':        (0, 100000)
    }
    lo, hi = ranges[occupation]
    return round(random.uniform(lo, hi), -3)

def compute_dpd(due_date, paid_date):
    if paid_date is None:
        return (date.today() - due_date).days
    return max(0, (paid_date - due_date).days)

# ── 1. CITY REFERENCE ──────────────────────────────────────────
print("Inserting city reference...")
for city, (state, tier) in CITIES.items():
    cur.execute("""
        INSERT INTO city_reference (city, city_tier, state)
        VALUES (%s, %s, %s) ON CONFLICT DO NOTHING
    """, (city, tier, state))
conn.commit()

# ── 2. CUSTOMERS ───────────────────────────────────────────────
print("Inserting customers...")
customer_ids = []
customer_profiles = {}
customer_meta = {}

for _ in range(2000):
    city = random.choice(list(CITIES.keys()))
    occupation = random.choice(OCCUPATION_TYPES)
    dob = random_date(date(1955, 1, 1), date(2002, 12, 31))
    joining = random_date(date(2018, 1, 1), date(2023, 12, 31))
    gender = random.choice(['male', 'female', 'other'])
    profile = assign_profile()

    cur.execute("""
        INSERT INTO customers
            (full_name, date_of_birth, gender, occupation_type, city, joining_date, is_active)
        VALUES (%s, %s, %s, %s, %s, %s, %s)
        RETURNING customer_id
    """, (fake.name(), dob, gender, occupation, city, joining, True))

    cid = cur.fetchone()[0]
    customer_ids.append(cid)
    customer_profiles[cid] = profile
    customer_meta[cid] = {
        'occupation': occupation,
        'joining_date': joining,
        'city': city,
        'dob': dob,
        'profile': profile
    }

conn.commit()
print(f"  {len(customer_ids)} customers inserted.")

# ── 3. ACCOUNTS ────────────────────────────────────────────────
print("Inserting accounts...")
account_map = {}

for cid in customer_ids:
    meta = customer_meta[cid]
    occ = meta['occupation']

    if occ == 'salaried':
        acc_type = 'salary'
        channel = 'employer'
        deposit = round(random.uniform(10000, 100000), 2)
    elif occ == 'business_owner':
        acc_type = 'current'
        channel = random.choice(['branch', 'online'])
        deposit = round(random.uniform(50000, 500000), 2)
    else:
        acc_type = 'savings'
        channel = random.choice(['branch', 'online'])
        deposit = round(random.uniform(5000, 80000), 2)

    cur.execute("""
        INSERT INTO accounts
            (customer_id, account_type, opening_date, initial_deposit,
             opening_channel, current_balance, is_active)
        VALUES (%s, %s, %s, %s, %s, %s, %s)
        RETURNING account_id
    """, (cid, acc_type, meta['joining_date'], deposit, channel, deposit, True))

    account_map[cid] = (cur.fetchone()[0], deposit)

conn.commit()
print(f"  {len(account_map)} accounts inserted.")

# ── 4. TRANSACTIONS ────────────────────────────────────────────
print("Inserting transactions...")
txn_count = 0

for cid, (aid, initial_deposit) in account_map.items():
    meta = customer_meta[cid]
    profile = meta['profile']
    occ = meta['occupation']
    start_date = meta['joining_date']
    balance = initial_deposit
    current = start_date

    months = (date(2024, 12, 31) - start_date).days // 30

    for m in range(months):
        month_date = date(start_date.year + (start_date.month + m - 1) // 12,
                          (start_date.month + m - 1) % 12 + 1, 1)

        # Salary credit for salaried
        if occ == 'salaried':
            salary = round(random.uniform(25000, 150000), 2)
            balance += salary
            cur.execute("""
                INSERT INTO transactions
                    (account_id, customer_id, transaction_date, transaction_type,
                     transaction_mode, amount, balance_after, description)
                VALUES (%s, %s, %s, 'credit', 'salary_credit', %s, %s, %s)
            """, (aid, cid, month_date.replace(day=1), salary, balance, 'Monthly salary credit'))
            txn_count += 1

        # Monthly debits
        if profile == 'stable':
            num_debits = random.randint(8, 15)
            debit_ratio = random.uniform(0.4, 0.7)
        elif profile == 'mild_stress':
            num_debits = random.randint(10, 18)
            debit_ratio = random.uniform(0.6, 0.85)
        elif profile == 'distressed':
            num_debits = random.randint(15, 25)
            debit_ratio = random.uniform(0.8, 1.1)
        else:  # sophisticated
            num_debits = random.randint(5, 12)
            debit_ratio = random.uniform(0.3, 0.5)

        monthly_spend = balance * debit_ratio / num_debits if balance > 0 else 500

        modes = ['upi', 'neft', 'imps', 'atm', 'pos']
        for _ in range(num_debits):
            amt = round(max(100, monthly_spend * random.uniform(0.5, 1.5)), 2)
            if amt >= balance and balance > 100:
                amt = round(balance * 0.3, 2)
            if balance - amt < 0:
                continue
            balance = round(balance - amt, 2)
            txn_date = month_date.replace(day=random.randint(1, 28))
            cur.execute("""
                INSERT INTO transactions
                    (account_id, customer_id, transaction_date, transaction_type,
                     transaction_mode, amount, balance_after, description)
                VALUES (%s, %s, %s, 'debit', %s, %s, %s, %s)
            """, (aid, cid, txn_date, random.choice(modes), amt, balance, 'Monthly expense'))
            txn_count += 1

                # Interest credit quarterly
        if m % 3 == 0:
            interest = round(balance * 0.01, 2)
            if interest > 0:
                balance += interest
                cur.execute("""
                    INSERT INTO transactions
                        (account_id, customer_id, transaction_date, transaction_type,
                         transaction_mode, amount, balance_after, description)
                    VALUES (%s, %s, %s, 'credit', 'interest_credit', %s, %s, %s)
                """, (aid, cid, month_date.replace(day=random.randint(1, 28)),
                      interest, balance, 'Quarterly interest credit'))
                txn_count += 1
conn.commit()
print(f"  {txn_count} transactions inserted.")

# ── 5. CREDIT CARDS ────────────────────────────────────────────
print("Inserting credit cards...")
card_map = {}

for cid in customer_ids:
    if random.random() > 0.60:
        continue
    meta = customer_meta[cid]
    _, initial_deposit = account_map[cid]
    limit = get_credit_limit(meta['occupation'], initial_deposit)
    profile = meta['profile']

    variant = 'classic'
    if limit > 200000: variant = 'signature'
    elif limit > 100000: variant = 'platinum'
    elif limit > 50000: variant = 'gold'

    issue_end = max(meta['joining_date'], date(2023, 6, 30))
    issue = random_date(meta['joining_date'], issue_end)
    expiry = issue.replace(year=issue.year + 5)
    card_num = ' '.join([''.join([str(random.randint(0,9)) for _ in range(4)]) for _ in range(4)])

    cur.execute("""
        INSERT INTO credit_cards
            (customer_id, card_number, credit_limit, current_balance,
             issue_date, expiry_date, card_status, card_variant)
        VALUES (%s, %s, %s, 0, %s, %s, 'active', %s)
        RETURNING card_id
    """, (cid, card_num, limit, issue, expiry, variant))

    card_map[cid] = (cur.fetchone()[0], limit, issue)

conn.commit()
print(f"  {len(card_map)} credit cards inserted.")

# ── 6. CARD TRANSACTIONS & PAYMENTS ───────────────────────────
print("Inserting card transactions and payments...")
card_txn_count = 0
card_pay_count = 0

for cid, (card_id, limit, issue_date) in card_map.items():
    profile = customer_profiles[cid]
    start = issue_date
    months = (date(2024, 12, 31) - start).days // 30
    running_balance = 0

    for m in range(months):
        month_date = date(start.year + (start.month + m - 1) // 12,
                          (start.month + m - 1) % 12 + 1, 1)

        # Spending mix by profile
        if profile == 'stable':
            groups = ['luxury', 'essential', 'utility', 'travel']
            weights = [0.3, 0.4, 0.2, 0.1]
            spend_ratio = random.uniform(0.2, 0.5)
        elif profile == 'mild_stress':
            groups = ['essential', 'utility', 'luxury', 'travel']
            weights = [0.5, 0.3, 0.1, 0.1]
            spend_ratio = random.uniform(0.5, 0.75)
        elif profile == 'distressed':
            stress_month = months // 2
            if m < stress_month:
                groups = ['luxury', 'essential', 'utility']
                weights = [0.4, 0.4, 0.2]
                spend_ratio = random.uniform(0.4, 0.6)
            else:
                groups = ['essential', 'utility', 'cash_advance', 'risk']
                weights = [0.5, 0.2, 0.2, 0.1]
                spend_ratio = random.uniform(0.8, 1.0)
        else:  # sophisticated
            groups = ['luxury', 'travel', 'essential']
            weights = [0.5, 0.3, 0.2]
            spend_ratio = random.uniform(0.3, 0.6)

        monthly_spend = round(limit * spend_ratio, 2)
        num_txns = random.randint(5, 20)
        per_txn = monthly_spend / num_txns

        for _ in range(num_txns):
            grp = random.choices(groups, weights=weights)[0]
            mcc_code, mcc_cat = random.choice(MCC_PROFILES[grp])
            amt = round(max(100, per_txn * random.uniform(0.5, 1.5)), 2)
            txn_date = month_date.replace(day=random.randint(1, 28))
            city = customer_meta[cid]['city']

            cur.execute("""
                INSERT INTO card_transactions
                    (card_id, customer_id, transaction_date, amount,
                     mcc_code, mcc_category, mcc_group, merchant_name,
                     transaction_city, is_international)
                VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
            """, (card_id, cid, txn_date, amt, mcc_code, mcc_cat, grp,
                  fake.company(), city, random.random() < 0.05))
            card_txn_count += 1
            running_balance += amt

        # Payment behavior
        statement_bal = round(min(running_balance, limit), 2)
        min_due = round(statement_bal * 0.05, 2)
        due_date = month_date.replace(day=25)

        if profile == 'stable':
            amount_paid = statement_bal
            paid_date = due_date - timedelta(days=random.randint(0, 5))
            status = 'full'
        elif profile == 'sophisticated':
            amount_paid = statement_bal
            paid_date = due_date - timedelta(days=random.randint(1, 7))
            status = 'full'
        elif profile == 'mild_stress':
            if random.random() < 0.6:
                amount_paid = statement_bal
                paid_date = due_date + timedelta(days=random.randint(0, 5))
                status = 'full'
            else:
                amount_paid = round(statement_bal * random.uniform(0.3, 0.8), 2)
                paid_date = due_date + timedelta(days=random.randint(0, 15))
                status = 'partial'
        else:  # distressed
            stress_month = months // 2
            if m < stress_month:
                amount_paid = round(statement_bal * random.uniform(0.5, 0.9), 2)
                paid_date = due_date + timedelta(days=random.randint(3, 20))
                status = 'partial'
            else:
                if random.random() < 0.4:
                    amount_paid = 0
                    paid_date = None
                    status = 'missed'
                else:
                    amount_paid = min_due
                    paid_date = due_date + timedelta(days=random.randint(5, 30))
                    status = 'minimum'

        running_balance = max(0, statement_bal - amount_paid)

        cur.execute("""
            INSERT INTO card_payments
                (card_id, customer_id, billing_month, statement_balance,
                 minimum_due, amount_paid, due_date, paid_date, payment_status)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s)
        """, (card_id, cid, month_date, statement_bal, min_due,
              amount_paid, due_date, paid_date, status))
        card_pay_count += 1

conn.commit()
print(f"  {card_txn_count} card transactions inserted.")
print(f"  {card_pay_count} card payments inserted.")

# ── 7. LOANS ──────────────────────────────────────────────────
print("Inserting loans...")
loan_map = {}

for cid in customer_ids:
    if random.random() > 0.40:
        continue
    meta = customer_meta[cid]
    occ = meta['occupation']
    income = get_stated_income(occ)

    loan_type = random.choice(['personal', 'home', 'auto', 'education', 'business'])
    if occ == 'student': loan_type = 'education'
    if occ == 'business_owner' and random.random() < 0.5: loan_type = 'business'

    ranges = {
        'personal':  (100000, 1000000),
        'home':      (2000000, 10000000),
        'auto':      (300000, 2000000),
        'education': (200000, 2000000),
        'business':  (500000, 5000000)
    }
    principal = round(random.uniform(*ranges[loan_type]), -3)
    rate = round(random.uniform(8.5, 18.0), 2)
    tenure = random.choice([12, 24, 36, 48, 60, 84, 120, 180, 240])
    monthly_rate = rate / (12 * 100)
    emi = round(principal * monthly_rate * (1 + monthly_rate)**tenure /
                ((1 + monthly_rate)**tenure - 1), 2)
    disbursal_end = max(meta['joining_date'], date(2023, 6, 30))
    disbursal = random_date(meta['joining_date'], disbursal_end)
    end = disbursal.replace(year=disbursal.year + tenure // 12)

    cur.execute("""
        INSERT INTO loans
            (customer_id, loan_type, principal_amount, outstanding_amount,
             interest_rate, tenure_months, emi_amount, disbursal_date,
             end_date, loan_status, is_collateralized, stated_income)
        VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, 'active', FALSE, %s)
        RETURNING loan_id
    """, (cid, loan_type, principal, principal, rate, tenure, emi,
          disbursal, end, income))

    loan_map[cid] = (cur.fetchone()[0], principal, emi, disbursal, tenure)

conn.commit()
print(f"  {len(loan_map)} loans inserted.")

# ── 8. LOAN PAYMENTS ──────────────────────────────────────────
print("Inserting loan payments...")
loan_pay_count = 0

for cid, (loan_id, principal, emi, disbursal, tenure) in loan_map.items():
    profile = customer_profiles[cid]
    outstanding = principal
    stress_start = tenure // 2

    for m in range(tenure):
        due = disbursal.replace(
            year=disbursal.year + (disbursal.month + m - 1) // 12,
            month=(disbursal.month + m - 1) % 12 + 1,
            day=5
        )
        if due > date.today():
            break

        if profile == 'stable':
            paid = due + timedelta(days=random.randint(0, 2))
            amt = emi
            status = 'on_time'
            penalty = 0
        elif profile == 'sophisticated':
            paid = due - timedelta(days=random.randint(1, 5))
            amt = emi
            status = 'on_time'
            penalty = 0
        elif profile == 'mild_stress':
            delay = random.randint(0, 20)
            paid = due + timedelta(days=delay)
            amt = emi if delay < 10 else round(emi * random.uniform(0.7, 1.0), 2)
            status = 'on_time' if delay == 0 else ('late' if amt >= emi else 'partial')
            penalty = round(emi * 0.02, 2) if delay > 10 else 0
        else:  # distressed
            if m < stress_start:
                delay = random.randint(0, 10)
                paid = due + timedelta(days=delay)
                amt = emi
                status = 'on_time' if delay == 0 else 'late'
                penalty = 0
            else:
                r = random.random()
                if r < 0.35:
                    paid = None
                    amt = 0
                    status = 'missed'
                    penalty = round(emi * 0.03, 2)
                elif r < 0.65:
                    paid = due + timedelta(days=random.randint(20, 60))
                    amt = round(emi * random.uniform(0.4, 0.8), 2)
                    status = 'partial'
                    penalty = round(emi * 0.02, 2)
                else:
                    paid = due + timedelta(days=random.randint(5, 25))
                    amt = emi
                    status = 'late'
                    penalty = round(emi * 0.01, 2)

        dpd = compute_dpd(due, paid)
        outstanding = max(0, outstanding - amt)

        cur.execute("""
            INSERT INTO loan_payments
                (loan_id, customer_id, due_date, paid_date, emi_amount,
                 amount_paid, dpd, payment_status, penalty_charged)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s)
        """, (loan_id, cid, due, paid, emi, amt, dpd, status, penalty))
        loan_pay_count += 1

    status_final = 'active'
    if profile == 'distressed':
        status_final = 'defaulted'
    cur.execute("UPDATE loans SET outstanding_amount = %s, loan_status = %s WHERE loan_id = %s",
                (round(outstanding, 2), status_final, loan_id))

conn.commit()
print(f"  {loan_pay_count} loan payments inserted.")

# ── 9. INVESTMENTS ────────────────────────────────────────────
print("Inserting investments...")
portfolio_map = {}

for cid in customer_ids:
    if random.random() > 0.35:
        continue
    meta = customer_meta[cid]
    profile = meta['profile']

    risk = 'moderate'
    if profile == 'sophisticated': risk = random.choice(['moderate', 'aggressive'])
    elif profile == 'distressed': risk = 'aggressive'
    elif profile == 'stable': risk = random.choice(['conservative', 'moderate'])

    opening_end = max(meta['joining_date'], date(2023, 1, 1))
    opening = random_date(meta['joining_date'], opening_end)

    cur.execute("""
        INSERT INTO investments (customer_id, opening_date, risk_profile, portfolio_status)
        VALUES (%s, %s, %s, 'active') RETURNING portfolio_id
    """, (cid, opening, risk))

    portfolio_map[cid] = cur.fetchone()[0]

conn.commit()
print(f"  {len(portfolio_map)} portfolios inserted.")

# ── 10. HOLDINGS & INVESTMENT TRANSACTIONS ────────────────────
print("Inserting holdings and investment transactions...")
holding_count = 0
inv_txn_count = 0

for cid, portfolio_id in portfolio_map.items():
    profile = customer_profiles[cid]
    num_holdings = random.randint(2, 5)
    selected_assets = random.sample(ASSETS, num_holdings)
    total_invested = 0
    holding_ids = []
    holding_values = []

    for asset_name, asset_type in selected_assets:
        purchase_price = round(random.uniform(50, 5000), 2)
        quantity = round(random.uniform(1, 200), 4)
        purchase_end = max(customer_meta[cid]['joining_date'], date(2023, 6, 30))
        purchase_date = random_date(customer_meta[cid]['joining_date'], purchase_end)
        # Organic outperformance for sophisticated profile
        if profile == 'sophisticated' and random.random() < 0.4:
            growth = random.uniform(2.0, 5.0)
        elif profile == 'distressed':
            growth = random.uniform(0.5, 0.9)
        else:
            growth = random.uniform(0.8, 1.6)

        current_price = round(purchase_price * growth, 2)
        is_transferred = random.random() < 0.08
        transfer_cost = round(purchase_price * random.uniform(0.8, 1.2), 2) \
            if is_transferred else None
        purchase_value = purchase_price * quantity
        total_invested += purchase_value
        holding_values.append((purchase_value, current_price * quantity))

        cur.execute("""
            INSERT INTO holdings
                (portfolio_id, customer_id, asset_name, asset_type,
                 quantity, purchase_price, current_price, purchase_date,
                 purchase_weight, current_weight,
                 is_transferred, transfer_cost_basis,
                 is_collateralized, pledged_against_loan_id)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, FALSE, NULL)
            RETURNING holding_id
        """, (portfolio_id, cid, asset_name, asset_type,
              quantity, purchase_price, current_price, purchase_date,
              0, 0, is_transferred, transfer_cost))

        holding_ids.append(cur.fetchone()[0])
        holding_count += 1

        # Buy transaction
        cur.execute("""
            INSERT INTO investment_transactions
                (portfolio_id, holding_id, customer_id, transaction_date,
                 transaction_type, quantity, price_at_txn, total_value, sell_reason)
            VALUES (%s, %s, %s, %s, 'buy', %s, %s, %s, NULL)
        """, (portfolio_id, holding_ids[-1], cid, purchase_date,
              quantity, purchase_price, round(purchase_price * quantity, 2)))
        inv_txn_count += 1

    # Update purchase and current weights
    total_current = sum(cv for _, cv in holding_values)
    for i, hid in enumerate(holding_ids):
        pw = round((holding_values[i][0] / total_invested) * 100, 2) \
            if total_invested > 0 else 0
        cw = round((holding_values[i][1] / total_current) * 100, 2) \
            if total_current > 0 else 0
        cur.execute("""
            UPDATE holdings SET purchase_weight = %s, current_weight = %s
            WHERE holding_id = %s
        """, (pw, cw, hid))

    # Sell transactions for distressed and sophisticated
    if profile == 'distressed' and len(holding_ids) > 0:
        sell_hid = random.choice(holding_ids)
        sell_qty = round(random.uniform(0.3, 0.8) *
                         random.uniform(1, 50), 4)
        cur.execute("SELECT current_price FROM holdings WHERE holding_id = %s", (sell_hid,))
        sell_price = float(cur.fetchone()[0])
        sell_date = random_date(date(2023, 6, 1), date(2024, 12, 31))
        cur.execute("""
            INSERT INTO investment_transactions
                (portfolio_id, holding_id, customer_id, transaction_date,
                 transaction_type, quantity, price_at_txn, total_value, sell_reason)
            VALUES (%s, %s, %s, %s, 'sell', %s, %s, %s, 'distress')
        """, (portfolio_id, sell_hid, cid, sell_date,
              sell_qty, sell_price, round(sell_qty * sell_price, 2)))
        inv_txn_count += 1

    if profile == 'sophisticated' and len(holding_ids) > 0:
        sell_hid = random.choice(holding_ids)
        sell_qty = round(random.uniform(5, 30), 4)
        cur.execute("SELECT current_price, purchase_price FROM holdings WHERE holding_id = %s",
                    (sell_hid,))
        row = cur.fetchone()
        sell_price, buy_price = float(row[0]), float(row[1])
        sell_month = random.randint(10, 12)
        sell_date = date(random.randint(2022, 2024), sell_month,
                         random.randint(1, 28))
        reason = 'tax_harvest' if sell_price < buy_price else 'rebalance'
        cur.execute("""
            INSERT INTO investment_transactions
                (portfolio_id, holding_id, customer_id, transaction_date,
                 transaction_type, quantity, price_at_txn, total_value, sell_reason)
            VALUES (%s, %s, %s, %s, 'sell', %s, %s, %s, %s)
        """, (portfolio_id, sell_hid, cid, sell_date,
              sell_qty, sell_price, round(sell_qty * sell_price, 2), reason))
        inv_txn_count += 1

conn.commit()
print(f"  {holding_count} holdings inserted.")
print(f"  {inv_txn_count} investment transactions inserted.")

# ── 11. MACRO INDEX ───────────────────────────────────────────
print("Inserting macro index...")
cur.execute("""
    CREATE TABLE IF NOT EXISTS macro_index (
        month           DATE NOT NULL,
        mcc_group       VARCHAR(20) NOT NULL,
        avg_spend       NUMERIC(15,2),
        PRIMARY KEY (month, mcc_group)
    );

    INSERT INTO macro_index (month, mcc_group, avg_spend)
    SELECT
        DATE_TRUNC('month', transaction_date)::DATE AS month,
        mcc_group,
        ROUND(AVG(amount)::NUMERIC, 2) AS avg_spend
    FROM card_transactions
    GROUP BY DATE_TRUNC('month', transaction_date), mcc_group
    ON CONFLICT DO NOTHING;
""")
conn.commit()
print("  Macro index populated.")

# ── DONE ──────────────────────────────────────────────────────
cur.close()
conn.close()
print("\nData generation complete.")
-- BankOS: Unified Financial Intelligence Platform
-- Schema: Table Definitions

CREATE SCHEMA IF NOT EXISTS bankos;
SET search_path TO bankos;

CREATE TABLE customers (
    customer_id       SERIAL PRIMARY KEY,
    full_name         VARCHAR(100) NOT NULL,
    date_of_birth     DATE NOT NULL,
    gender            VARCHAR(10) CHECK (gender IN ('male', 'female', 'other')),
    occupation_type   VARCHAR(30) CHECK (occupation_type IN ('salaried', 'self_employed', 'business_owner', 'retired', 'student')),
    city              VARCHAR(50),
    joining_date      DATE NOT NULL,
    is_active         BOOLEAN DEFAULT TRUE,
    created_at        TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE city_reference (
    city              VARCHAR(50) PRIMARY KEY,
    city_tier         INTEGER CHECK (city_tier IN (1, 2, 3)),
    state             VARCHAR(50)
);

CREATE TABLE accounts (
    account_id          SERIAL PRIMARY KEY,
    customer_id         INTEGER NOT NULL REFERENCES customers(customer_id),
    account_type        VARCHAR(20) CHECK (account_type IN ('savings', 'current', 'salary')),
    opening_date        DATE NOT NULL,
    initial_deposit     NUMERIC(15,2) NOT NULL,
    opening_channel     VARCHAR(20) CHECK (opening_channel IN ('branch', 'online', 'employer')),
    current_balance     NUMERIC(15,2) NOT NULL DEFAULT 0,
    is_active           BOOLEAN DEFAULT TRUE,
    created_at          TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE transactions (
    transaction_id      SERIAL PRIMARY KEY,
    account_id          INTEGER NOT NULL REFERENCES accounts(account_id),
    customer_id         INTEGER NOT NULL REFERENCES customers(customer_id),
    transaction_date    TIMESTAMP NOT NULL,
    transaction_type    VARCHAR(20) CHECK (transaction_type IN ('credit', 'debit')),
    transaction_mode    VARCHAR(20) CHECK (transaction_mode IN ('upi', 'neft', 'imps', 'atm', 'emi_debit', 'salary_credit', 'interest_credit', 'pos')),
    amount              NUMERIC(15,2) NOT NULL CHECK (amount > 0),
    balance_after       NUMERIC(15,2) NOT NULL,
    merchant_name       VARCHAR(100),
    description         TEXT,
    created_at          TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE credit_cards (
    card_id             SERIAL PRIMARY KEY,
    customer_id         INTEGER NOT NULL REFERENCES customers(customer_id),
    card_number         VARCHAR(19) NOT NULL UNIQUE,
    credit_limit        NUMERIC(15,2) NOT NULL,
    current_balance     NUMERIC(15,2) NOT NULL DEFAULT 0,
    issue_date          DATE NOT NULL,
    expiry_date         DATE NOT NULL,
    card_status         VARCHAR(20) CHECK (card_status IN ('active', 'frozen', 'cancelled', 'expired')),
    card_variant        VARCHAR(20) CHECK (card_variant IN ('classic', 'gold', 'platinum', 'signature')),
    created_at          TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE card_transactions (
    card_txn_id         SERIAL PRIMARY KEY,
    card_id             INTEGER NOT NULL REFERENCES credit_cards(card_id),
    customer_id         INTEGER NOT NULL REFERENCES customers(customer_id),
    transaction_date    TIMESTAMP NOT NULL,
    amount              NUMERIC(15,2) NOT NULL CHECK (amount > 0),
    mcc_code            VARCHAR(10) NOT NULL,
    mcc_category        VARCHAR(50) NOT NULL,
    mcc_group           VARCHAR(20) CHECK (mcc_group IN ('luxury', 'essential', 'cash_advance', 'risk', 'utility', 'travel', 'healthcare', 'other')),
    merchant_name       VARCHAR(100),
    transaction_city    VARCHAR(50),
    is_international    BOOLEAN DEFAULT FALSE,
    created_at          TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE card_payments (
    payment_id          SERIAL PRIMARY KEY,
    card_id             INTEGER NOT NULL REFERENCES credit_cards(card_id),
    customer_id         INTEGER NOT NULL REFERENCES customers(customer_id),
    billing_month       DATE NOT NULL,
    statement_balance   NUMERIC(15,2) NOT NULL,
    minimum_due         NUMERIC(15,2) NOT NULL,
    amount_paid         NUMERIC(15,2) NOT NULL DEFAULT 0,
    due_date            DATE NOT NULL,
    paid_date           DATE,
    payment_status      VARCHAR(20) CHECK (payment_status IN ('full', 'minimum', 'partial', 'missed')),
    created_at          TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE loans (
    loan_id             SERIAL PRIMARY KEY,
    customer_id         INTEGER NOT NULL REFERENCES customers(customer_id),
    loan_type           VARCHAR(20) CHECK (loan_type IN ('personal', 'home', 'auto', 'education', 'business')),
    principal_amount    NUMERIC(15,2) NOT NULL,
    outstanding_amount  NUMERIC(15,2) NOT NULL,
    interest_rate       NUMERIC(5,2) NOT NULL,
    tenure_months       INTEGER NOT NULL,
    emi_amount          NUMERIC(15,2) NOT NULL,
    disbursal_date      DATE NOT NULL,
    end_date            DATE NOT NULL,
    loan_status         VARCHAR(20) CHECK (loan_status IN ('active', 'closed', 'defaulted', 'restructured')),
    is_collateralized   BOOLEAN DEFAULT FALSE,
    collateral_asset_id INTEGER,
    stated_income       NUMERIC(15,2),
    created_at          TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE loan_payments (
    payment_id          SERIAL PRIMARY KEY,
    loan_id             INTEGER NOT NULL REFERENCES loans(loan_id),
    customer_id         INTEGER NOT NULL REFERENCES customers(customer_id),
    due_date            DATE NOT NULL,
    paid_date           DATE,
    emi_amount          NUMERIC(15,2) NOT NULL,
    amount_paid         NUMERIC(15,2) NOT NULL DEFAULT 0,
    dpd                 INTEGER NOT NULL DEFAULT 0,
    payment_status      VARCHAR(20) CHECK (payment_status IN ('on_time', 'late', 'missed', 'partial')),
    penalty_charged     NUMERIC(15,2) DEFAULT 0,
    created_at          TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE investments (
    portfolio_id        SERIAL PRIMARY KEY,
    customer_id         INTEGER NOT NULL REFERENCES customers(customer_id),
    opening_date        DATE NOT NULL,
    risk_profile        VARCHAR(20) CHECK (risk_profile IN ('conservative', 'moderate', 'aggressive')),
    portfolio_status    VARCHAR(20) CHECK (portfolio_status IN ('active', 'closed', 'dormant')),
    created_at          TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE holdings (
    holding_id              SERIAL PRIMARY KEY,
    portfolio_id            INTEGER NOT NULL REFERENCES investments(portfolio_id),
    customer_id             INTEGER NOT NULL REFERENCES customers(customer_id),
    asset_name              VARCHAR(100) NOT NULL,
    asset_type              VARCHAR(20) CHECK (asset_type IN ('equity', 'mutual_fund', 'bond', 'etf', 'fd')),
    quantity                NUMERIC(15,4) NOT NULL,
    purchase_price          NUMERIC(15,2) NOT NULL,
    current_price           NUMERIC(15,2) NOT NULL,
    purchase_date           DATE NOT NULL,
    purchase_weight         NUMERIC(5,2),
    current_weight          NUMERIC(5,2),
    is_transferred          BOOLEAN DEFAULT FALSE,
    transfer_cost_basis     NUMERIC(15,2),
    is_collateralized       BOOLEAN DEFAULT FALSE,
    pledged_against_loan_id INTEGER,
    created_at              TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE investment_transactions (
    inv_txn_id          SERIAL PRIMARY KEY,
    portfolio_id        INTEGER NOT NULL REFERENCES investments(portfolio_id),
    holding_id          INTEGER NOT NULL REFERENCES holdings(holding_id),
    customer_id         INTEGER NOT NULL REFERENCES customers(customer_id),
    transaction_date    TIMESTAMP NOT NULL,
    transaction_type    VARCHAR(10) CHECK (transaction_type IN ('buy', 'sell')),
    quantity            NUMERIC(15,4) NOT NULL,
    price_at_txn        NUMERIC(15,2) NOT NULL,
    total_value         NUMERIC(15,2) NOT NULL,
    sell_reason         VARCHAR(20) CHECK (sell_reason IN ('tax_harvest', 'distress', 'rebalance', 'maturity', 'unclassified')),
    created_at          TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

ALTER TABLE loans
ADD CONSTRAINT fk_collateral_asset
FOREIGN KEY (collateral_asset_id)
REFERENCES holdings(holding_id);
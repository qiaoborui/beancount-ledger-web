package main

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

// spendStore is where each subject's monthly spend is kept: a file for one
// instance (spendLedger), Postgres when the relay runs as several
// (pgSpend), as on Cloud Run.
type spendStore interface {
	spentBy(subject string) (int64, error)
	charge(subject string, micros int64) error
}

// pgSpend keeps spend in one table, one row per month and subject; a charge
// is a single upsert, so concurrent instances never lose one.
type pgSpend struct {
	pool *pgxpool.Pool
	now  func() time.Time
}

const pgTimeout = 5 * time.Second

func openPGSpend(ctx context.Context, url string, now func() time.Time) (*pgSpend, error) {
	pool, err := pgxpool.New(ctx, url)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(ctx, pgTimeout)
	defer cancel()
	if _, err := pool.Exec(ctx, `CREATE TABLE IF NOT EXISTS relay_spend (
		month   text   NOT NULL,
		subject text   NOT NULL,
		micros  bigint NOT NULL DEFAULT 0,
		PRIMARY KEY (month, subject)
	)`); err != nil {
		pool.Close()
		return nil, err
	}
	return &pgSpend{pool: pool, now: now}, nil
}

func (p *pgSpend) spentBy(subject string) (int64, error) {
	ctx, cancel := context.WithTimeout(context.Background(), pgTimeout)
	defer cancel()
	var micros int64
	err := p.pool.QueryRow(ctx, `SELECT micros FROM relay_spend WHERE month = $1 AND subject = $2`,
		monthOf(p.now()), subject).Scan(&micros)
	if errors.Is(err, pgx.ErrNoRows) {
		return 0, nil
	}
	return micros, err
}

func (p *pgSpend) charge(subject string, micros int64) error {
	if micros <= 0 {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), pgTimeout)
	defer cancel()
	_, err := p.pool.Exec(ctx, `INSERT INTO relay_spend (month, subject, micros) VALUES ($1, $2, $3)
		ON CONFLICT (month, subject) DO UPDATE SET micros = relay_spend.micros + EXCLUDED.micros`,
		monthOf(p.now()), subject, micros)
	return err
}

package app

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	degconfig "github.com/deb-sig/double-entry-generator/v2/pkg/config"
	"github.com/spf13/viper"
)

type importEngine interface {
	ID() string
	RequiredFiles(importProviderConfig) []string
	Generate(context.Context, *Server, importEngineInput) error
}

type importGenerationSummary struct {
	// ParsedCount is the rows read, EntryCount the entries they became.
	ParsedCount int
	EntryCount  int
	Ignored     []string
	// Warnings are rows booked on an assumption the user should check.
	Warnings []string
}

type importEngineInput struct {
	Generation *importGenerationSummary
	ProviderID string
	Config     importProviderConfig
	InputFile  string
	OutputFile string
}

// statementImportEngine reads a bill, then books it. parse never sees an
// account of the ledger; book never sees the file.
type statementImportEngine struct {
	id string
	// ownBooking is set when book also works without a configuration file.
	ownBooking bool
	// noConfig is set for a channel that has no configuration file at all.
	noConfig bool
	parse    func(input importEngineInput) (importStatement, error)
	book     func(ctx context.Context, s *Server, input importEngineInput, statement importStatement) (importBooking, error)
}

func (engine statementImportEngine) ID() string {
	return engine.id
}

func (engine statementImportEngine) RequiredFiles(config importProviderConfig) []string {
	if engine.noConfig {
		return []string{"main.bean", "scripts/dedup_import.py"}
	}
	return []string{"main.bean", config.Config, "scripts/dedup_import.py"}
}

func (engine statementImportEngine) Generate(ctx context.Context, s *Server, input importEngineInput) error {
	statement, err := engine.parse(input)
	if err != nil {
		return err
	}
	book := engine.book
	if !engine.ownBooking && s.lacksImportConfig(input.Config.Config) {
		book = bookWithoutConfig
	}
	booking, err := book(ctx, s, input, statement)
	if err != nil {
		return err
	}
	if err := s.fillImportAccounts(ctx, input.ProviderID, statement, &booking); err != nil {
		return err
	}
	if err := checkBookingCoversStatement(statement, booking); err != nil {
		return err
	}
	if input.Generation != nil {
		summary := importGenerationSummary{
			ParsedCount: len(statement.Rows),
			EntryCount:  len(booking.Entries),
			Warnings:    append(append([]string(nil), statement.Warnings...), booking.Warnings...),
		}
		for _, skipped := range booking.Skipped {
			summary.Ignored = append(summary.Ignored, skipped.Reason)
		}
		*input.Generation = summary
	}
	if err := os.MkdirAll(filepath.Dir(input.OutputFile), 0o700); err != nil {
		return err
	}
	return os.WriteFile(input.OutputFile, []byte(renderBookedEntries(booking.Entries)), 0o600)
}

func loadDEGModuleConfig(ctx context.Context, s *Server, providerConfig importProviderConfig) (*degconfig.Config, error) {
	raw, err := s.readLedgerFileContent(ctx, providerConfig.Config)
	if errors.Is(err, errImportNeedsAccount) {
		return nil, err
	}
	if err != nil {
		return nil, fmt.Errorf("读取 DEG 配置失败 %s: %w", providerConfig.Config, err)
	}
	reader := viper.New()
	configType := strings.TrimPrefix(filepath.Ext(providerConfig.Config), ".")
	if configType == "yml" {
		configType = "yaml"
	}
	reader.SetConfigType(configType)
	if err := reader.ReadConfig(bytes.NewReader(raw)); err != nil {
		return nil, fmt.Errorf("读取 DEG 配置失败 %s: %w", providerConfig.Config, err)
	}
	config := &degconfig.Config{}
	if err := reader.Unmarshal(config); err != nil {
		return nil, fmt.Errorf("解析 DEG 配置失败 %s: %w", providerConfig.Config, err)
	}
	return config, nil
}

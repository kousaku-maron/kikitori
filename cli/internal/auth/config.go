package auth

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
)

// Config represents the persisted CLI configuration file (~/.config/kikitori/config.json).
// Only bucket-scoped R2 S3-compatible credentials are supported.
type Config struct {
	Endpoint        string `json:"endpoint,omitempty"`
	AccountID       string `json:"account_id,omitempty"`
	Bucket          string `json:"bucket,omitempty"`
	AccessKeyID     string `json:"access_key_id,omitempty"`
	SecretAccessKey string `json:"secret_access_key,omitempty"`
	Jurisdiction    string `json:"jurisdiction,omitempty"`
}

// rawConfig accepts legacy "token" solely to give a clear migration error.
type rawConfig struct {
	Config
	Token string `json:"token,omitempty"`
}

// Resolved holds the effective connection parameters after merging config file
// and environment variables, along with metadata for `kikitori auth status`.
type Resolved struct {
	ConfigPath         string
	ConfigExists       bool
	ConfigMode         os.FileMode
	ConfigPermInsecure bool
	Endpoint           string
	AccountID          string
	Bucket             string
	AccessKeyID        string
	SecretAccessKey    string
	Jurisdiction       string
	SourceEndpoint     string // "env" | "file" | ""
	SourceBucket       string
	SourceAccessKeyID  string
	SourceSecretKey    string
	LegacyTokenFound   bool
}

// DefaultConfigPath resolves the config file path using KIKITORI_CONFIG, then
// XDG_CONFIG_HOME, then ~/.config/kikitori/config.json.
func DefaultConfigPath(getenv func(string) string) (string, error) {
	if explicit := strings.TrimSpace(getenv("KIKITORI_CONFIG")); explicit != "" {
		return explicit, nil
	}
	if xdg := strings.TrimSpace(getenv("XDG_CONFIG_HOME")); xdg != "" {
		return filepath.Join(xdg, "kikitori", "config.json"), nil
	}
	if home := strings.TrimSpace(getenv("HOME")); home != "" {
		return filepath.Join(home, ".config", "kikitori", "config.json"), nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", fmt.Errorf("ホームディレクトリを取得できませんでした: %w", err)
	}
	return filepath.Join(home, ".config", "kikitori", "config.json"), nil
}

// Load reads configPath (if it exists) and merges environment variables on top.
func Load(configPath string, getenv func(string) string) (Resolved, error) {
	res := Resolved{ConfigPath: configPath}

	var fileCfg rawConfig
	if configPath != "" {
		info, err := os.Stat(configPath)
		if err == nil {
			res.ConfigExists = true
			res.ConfigMode = info.Mode().Perm()
			if runtime.GOOS != "windows" && (res.ConfigMode&0o077) != 0 {
				res.ConfigPermInsecure = true
			}
			data, readErr := os.ReadFile(configPath)
			if readErr != nil {
				return res, fmt.Errorf("設定ファイルを読めませんでした (%s): %w", configPath, readErr)
			}
			if unmarshalErr := json.Unmarshal(data, &fileCfg); unmarshalErr != nil {
				return res, fmt.Errorf("設定ファイルの JSON が壊れています (%s): %w", configPath, unmarshalErr)
			}
			if strings.TrimSpace(fileCfg.Token) != "" &&
				(strings.TrimSpace(fileCfg.AccessKeyID) == "" || strings.TrimSpace(fileCfg.SecretAccessKey) == "") {
				res.LegacyTokenFound = true
			}
		} else if !errors.Is(err, os.ErrNotExist) {
			return res, fmt.Errorf("設定ファイルを確認できませんでした (%s): %w", configPath, err)
		}
	}

	pick := func(envKey, fileVal string) (val, src string) {
		if v := strings.TrimSpace(getenv(envKey)); v != "" {
			return v, "env"
		}
		if v := strings.TrimSpace(fileVal); v != "" {
			return v, "file"
		}
		return "", ""
	}

	rawEndpoint, epSrc := pick("KIKITORI_R2_ENDPOINT", fileCfg.Endpoint)
	envAccount := strings.TrimSpace(getenv("KIKITORI_R2_ACCOUNT_ID"))
	fileAccount := strings.TrimSpace(fileCfg.AccountID)
	envBucket := strings.TrimSpace(getenv("KIKITORI_R2_BUCKET"))
	fileBucket := strings.TrimSpace(fileCfg.Bucket)
	jurisdiction, _ := pick("KIKITORI_R2_JURISDICTION", fileCfg.Jurisdiction)
	res.AccessKeyID, res.SourceAccessKeyID = pick("KIKITORI_R2_ACCESS_KEY_ID", fileCfg.AccessKeyID)
	res.SecretAccessKey, res.SourceSecretKey = pick("KIKITORI_R2_SECRET_ACCESS_KEY", fileCfg.SecretAccessKey)
	res.Jurisdiction = jurisdiction

	var parsed ParsedEndpoint
	if rawEndpoint != "" {
		var err error
		parsed, err = ParseEndpointURL(rawEndpoint)
		if err != nil {
			return res, err
		}
		res.Endpoint = parsed.BaseEndpoint
		res.SourceEndpoint = epSrc
	}

	// Account ID priority: env > parsed from env endpoint > file > parsed from file endpoint.
	switch {
	case envAccount != "":
		res.AccountID = envAccount
	case epSrc == "env" && parsed.AccountID != "":
		res.AccountID = parsed.AccountID
	case fileAccount != "":
		res.AccountID = fileAccount
	case parsed.AccountID != "":
		res.AccountID = parsed.AccountID
	}

	// Bucket priority: env > parsed from env endpoint > file > parsed from file endpoint.
	switch {
	case envBucket != "":
		res.Bucket = envBucket
		res.SourceBucket = "env"
	case epSrc == "env" && parsed.Bucket != "":
		res.Bucket = parsed.Bucket
		res.SourceBucket = "env"
	case fileBucket != "":
		res.Bucket = fileBucket
		res.SourceBucket = "file"
	case parsed.Bucket != "":
		res.Bucket = parsed.Bucket
		res.SourceBucket = "file"
	}

	if res.Jurisdiction == "" && parsed.Jurisdiction != "" {
		res.Jurisdiction = parsed.Jurisdiction
	}

	// If endpoint wasn't given directly, derive it from account ID + jurisdiction.
	if res.Endpoint == "" && res.AccountID != "" {
		derived, err := DefaultR2Endpoint(res.AccountID, res.Jurisdiction)
		if err != nil {
			return res, err
		}
		res.Endpoint = derived
		if envAccount != "" {
			res.SourceEndpoint = "env"
		} else {
			res.SourceEndpoint = "file"
		}
	}

	return res, nil
}

// Validate returns a user-facing error if required R2 S3 credentials are missing.
func (r Resolved) Validate() error {
	if r.LegacyTokenFound && (r.AccessKeyID == "" || r.SecretAccessKey == "") {
		return fmt.Errorf("旧方式の Cloudflare API トークン設定が見つかりました。`kikitori auth` を実行して、特定バケット限定の R2 API トークン（S3 Endpoint URL / Access Key ID / Secret Access Key）を設定し直してください")
	}
	if r.Endpoint == "" {
		return fmt.Errorf("S3 Endpoint URL が未設定です。`kikitori auth` を実行するか、KIKITORI_R2_ENDPOINT を設定してください")
	}
	if r.Bucket == "" {
		return fmt.Errorf("バケット名が未設定です。バケット付き S3 Endpoint URL で `kikitori auth` を実行するか、KIKITORI_R2_BUCKET を設定してください")
	}
	if r.AccessKeyID == "" || r.SecretAccessKey == "" {
		return fmt.Errorf("Access Key ID / Secret Access Key が未設定です。`kikitori auth` を実行するか、KIKITORI_R2_ACCESS_KEY_ID と KIKITORI_R2_SECRET_ACCESS_KEY を設定してください")
	}
	return nil
}

// Save writes cfg atomically with directory mode 0700 and file mode 0600.
func Save(configPath string, cfg Config) error {
	if strings.TrimSpace(configPath) == "" {
		return fmt.Errorf("設定ファイルのパスが空です")
	}
	clean := Config{
		Endpoint:        strings.TrimSpace(cfg.Endpoint),
		AccountID:       strings.TrimSpace(cfg.AccountID),
		Bucket:          strings.TrimSpace(cfg.Bucket),
		AccessKeyID:     strings.TrimSpace(cfg.AccessKeyID),
		SecretAccessKey: strings.TrimSpace(cfg.SecretAccessKey),
		Jurisdiction:    strings.TrimSpace(cfg.Jurisdiction),
	}
	dir := filepath.Dir(configPath)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("設定ディレクトリを作成できませんでした (%s): %w", dir, err)
	}
	data, err := json.MarshalIndent(clean, "", "  ")
	if err != nil {
		return fmt.Errorf("設定を JSON に変換できませんでした: %w", err)
	}
	data = append(data, '\n')

	tmp, err := os.CreateTemp(dir, ".config-*.json")
	if err != nil {
		return fmt.Errorf("一時ファイルを作成できませんでした: %w", err)
	}
	tmpPath := tmp.Name()
	cleanup := func() {
		_ = tmp.Close()
		_ = os.Remove(tmpPath)
	}
	if err := tmp.Chmod(0o600); err != nil {
		cleanup()
		return fmt.Errorf("設定ファイルの権限を設定できませんでした: %w", err)
	}
	if _, err := tmp.Write(data); err != nil {
		cleanup()
		return fmt.Errorf("設定ファイルに書き込めませんでした: %w", err)
	}
	if err := tmp.Sync(); err != nil {
		cleanup()
		return fmt.Errorf("設定ファイルを保存できませんでした: %w", err)
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmpPath)
		return fmt.Errorf("設定ファイルを閉じられませんでした: %w", err)
	}
	if err := os.Rename(tmpPath, configPath); err != nil {
		_ = os.Remove(tmpPath)
		return fmt.Errorf("設定ファイルを配置できませんでした: %w", err)
	}
	// Ensure final permissions are 0600 even on filesystems that alter temp perms on rename.
	_ = os.Chmod(configPath, 0o600)
	return nil
}

// Delete removes configPath. Missing files are treated as already logged out.
func Delete(configPath string) (removed bool, err error) {
	if err := os.Remove(configPath); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return false, nil
		}
		return false, fmt.Errorf("設定ファイルを削除できませんでした (%s): %w", configPath, err)
	}
	return true, nil
}

// MaskKey masks an Access Key ID for display without revealing the full value.
func MaskKey(key string) string {
	k := strings.TrimSpace(key)
	if k == "" {
		return ""
	}
	if len(k) <= 8 {
		return "****"
	}
	return k[:4] + "..." + k[len(k)-4:]
}

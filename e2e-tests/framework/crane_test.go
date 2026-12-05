package framework

import (
	"reflect"
	"strings"
	"testing"
)

func TestBuildExportArgsGroupKind(t *testing.T) {
	for _, tc := range []struct {
		name string
		opts ExportOptions
		want []string
	}{
		{"include", ExportOptions{IncludeGK: []string{"apps/Deployment", "v1/ConfigMap"}}, []string{"export", "--context", "src", "--include-gk", "apps/Deployment", "--include-gk", "v1/ConfigMap"}},
		{"exclude", ExportOptions{ExcludeGK: []string{"apps/Deployment"}}, []string{"export", "--context", "src", "--exclude-gk", "apps/Deployment"}},
		{"none", ExportOptions{}, []string{"export", "--context", "src"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := buildExportArgs("src", tc.opts); !reflect.DeepEqual(got, tc.want) {
				t.Fatalf("buildExportArgs() = %#v, want %#v", got, tc.want)
			}
		})
	}
}

func TestBuildTransferPVCArgs(t *testing.T) {
	tests := []struct {
		name string
		opts TransferPVCOptions
		want []string
	}{
		{
			name: "default direct transfer omits custom image",
			opts: TransferPVCOptions{
				SourceContext:   "src",
				TargetContext:   "tgt",
				PVCName:         "data",
				PVCNamespaceMap: "source:target",
				Endpoint:        "route",
			},
			want: []string{"transfer-pvc", "--source-context", "src", "--destination-context", "tgt", "--pvc-name", "data", "--pvc-namespace", "source:target", "--endpoint", "route"},
		},
		{
			name: "custom image applies to direct transfer",
			opts: TransferPVCOptions{
				SourceContext:   "src",
				TargetContext:   "tgt",
				PVCName:         "data",
				PVCNamespaceMap: "source:target",
				RsyncImage:      "registry.example/rsync:test",
				Endpoint:        "route",
			},
			want: []string{"transfer-pvc", "--source-context", "src", "--destination-context", "tgt", "--pvc-name", "data", "--pvc-namespace", "source:target", "--source-image", "registry.example/rsync:test", "--destination-image", "registry.example/rsync:test", "--endpoint", "route"},
		},
		{
			name: "verify flag applies to direct transfer",
			opts: TransferPVCOptions{
				SourceContext:   "src",
				TargetContext:   "tgt",
				PVCName:         "data",
				PVCNamespaceMap: "source:target",
				Endpoint:        "route",
				Verify:          true,
			},
			want: []string{"transfer-pvc", "--source-context", "src", "--destination-context", "tgt", "--pvc-name", "data", "--pvc-namespace", "source:target", "--endpoint", "route", "--verify"},
		},
		{
			name: "custom image applies to indirect transfer",
			opts: TransferPVCOptions{
				SourceContext:      "src",
				TargetContext:      "tgt",
				PVCName:            "data",
				PVCNamespaceMap:    "source:target",
				RsyncImage:         "registry.example/rsync:test",
				CloudStorage:       "remote:bucket",
				RcloneConfigSecret: "rclone-config",
			},
			want: []string{"transfer-pvc", "--source-context", "src", "--destination-context", "tgt", "--pvc-name", "data", "--pvc-namespace", "source:target", "--source-image", "registry.example/rsync:test", "--destination-image", "registry.example/rsync:test", "--cloud-storage", "remote:bucket", "--rclone-config-secret", "rclone-config"},
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := buildTransferPVCArgs(tt.opts); !reflect.DeepEqual(got, tt.want) {
				t.Fatalf("buildTransferPVCArgs() = %#v, want %#v", got, tt.want)
			}
		})
	}
}

func TestTransferPVCWithOutputRejectsVerifyWithCloudStorage(t *testing.T) {
	tests := []struct {
		name string
		opts TransferPVCOptions
	}{
		{
			name: "cloud storage set",
			opts: TransferPVCOptions{CloudStorage: "remote:bucket", Verify: true},
		},
		{
			name: "explicit cloud storage with inheritance disabled",
			opts: TransferPVCOptions{CloudStorage: "remote:bucket", DisableCloudStorage: true, Verify: true},
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			runner := CraneRunner{Bin: "crane-that-must-not-run"}
			opts := tt.opts
			opts.SourceContext = "src"
			opts.TargetContext = "tgt"
			opts.PVCName = "data"
			opts.PVCNamespaceMap = "source:target"
			_, err := runner.TransferPVCWithOutput(opts)
			if err == nil {
				t.Fatal("TransferPVCWithOutput() accepted --verify with cloud storage")
			}
			if !strings.Contains(err.Error(), "DisableCloudStorage") {
				t.Fatalf("TransferPVCWithOutput() error = %v, want it to mention DisableCloudStorage", err)
			}
		})
	}
}

package e2e

import (
	"os"
	"path/filepath"

	"github.com/konveyor/crane/e2e-tests/config"
	. "github.com/konveyor/crane/e2e-tests/framework"
	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/util/uuid"
	"sigs.k8s.io/yaml"
)

var _ = Describe("Export group/kind filtering", func() {
	It("filters named namespace resources by group and kind", Label("tier0"), func() {
		Expect(config.SourceContext).NotTo(BeEmpty())
		paths, err := NewScenarioPaths("crane-export-gk-*")
		Expect(err).NotTo(HaveOccurred())
		DeferCleanup(func() { Expect(os.RemoveAll(paths.TempDir)).To(Succeed()) })

		namespace := "crane-gk-" + string(uuid.NewUUID())
		kubectl := KubectlRunner{Bin: "kubectl", Context: config.SourceContext}
		DeferCleanup(func() {
			_, err := kubectl.Run("delete", "namespace", namespace, "--ignore-not-found", "--wait=false")
			Expect(err).NotTo(HaveOccurred())
		})
		Expect(kubectl.CreateNamespace(namespace)).To(Succeed())
		Expect(kubectl.ApplyYAMLSpec(`apiVersion: v1
kind: ConfigMap
metadata:
  name: gk-config
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: gk-deployment
spec:
  replicas: 0
  selector:
    matchLabels:
      app: gk-fixture
  template:
    metadata:
      labels:
        app: gk-fixture
    spec:
      containers:
      - name: fixture
        image: example.invalid/fixture:unused
`, namespace)).To(Succeed())

		runner := CraneRunner{Bin: config.CraneBin, SourceContext: config.SourceContext, WorkDir: paths.TempDir}
		for _, tc := range []struct {
			name                  string
			include, exclude      []string
			deployment, configMap bool
		}{
			{name: "include", include: []string{"apps/Deployment"}, deployment: true},
			{name: "exclude", exclude: []string{"apps/Deployment"}, configMap: true},
		} {
			By("Exporting with " + tc.name + " group/kind filtering")
			dir := filepath.Join(paths.TempDir, tc.name)
			Expect(runner.Export(ExportOptions{Namespace: namespace, ExportDir: dir, IncludeGK: tc.include, ExcludeGK: tc.exclude})).To(Succeed())

			foundDeployment, foundConfigMap := false, false
			err := filepath.WalkDir(filepath.Join(dir, "resources", namespace), func(path string, entry os.DirEntry, walkErr error) error {
				if walkErr != nil {
					return walkErr
				}
				if entry.IsDir() || filepath.Ext(path) != ".yaml" {
					return nil
				}
				data, err := os.ReadFile(path)
				if err != nil {
					return err
				}
				var object unstructured.Unstructured
				if err := yaml.Unmarshal(data, &object.Object); err != nil {
					return err
				}
				if object.GetNamespace() != namespace {
					return nil
				}
				gvk := object.GroupVersionKind()
				if gvk.Group == "apps" && gvk.Kind == "Deployment" && object.GetName() == "gk-deployment" {
					foundDeployment = true
				}
				if gvk.Group == "" && gvk.Kind == "ConfigMap" && object.GetName() == "gk-config" {
					foundConfigMap = true
				}
				return nil
			})
			Expect(err).NotTo(HaveOccurred())
			Expect(foundDeployment).To(Equal(tc.deployment), tc.name+" deployment")
			Expect(foundConfigMap).To(Equal(tc.configMap), tc.name+" configmap")
		}
	})
})

package k8s

import (
	"bufio"
	"bytes"
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"strings"
	"time"
)

// Kube is a minimal client for the Kubernetes API from inside a pod, using
// the pod's service account. The upgrader needs a handful of get/patch
// calls; a full client library would be most of the binary.
type Kube struct {
	base  string
	token string
	http  *http.Client
}

const saDir = "/var/run/secrets/kubernetes.io/serviceaccount"

// InCluster builds the client from the service account mounted in the pod.
func InCluster() (*Kube, error) {
	host, port := os.Getenv("KUBERNETES_SERVICE_HOST"), os.Getenv("KUBERNETES_SERVICE_PORT")
	if host == "" || port == "" {
		return nil, fmt.Errorf("not running in a Kubernetes pod (KUBERNETES_SERVICE_HOST unset)")
	}
	token, err := os.ReadFile(saDir + "/token")
	if err != nil {
		return nil, err
	}
	ca, err := os.ReadFile(saDir + "/ca.crt")
	if err != nil {
		return nil, err
	}
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM(ca) {
		return nil, fmt.Errorf("service account ca.crt holds no certificate")
	}
	return &Kube{
		base:  "https://" + host + ":" + port,
		token: strings.TrimSpace(string(token)),
		http:  &http.Client{Timeout: 30 * time.Second, Transport: &http.Transport{TLSClientConfig: &tls.Config{RootCAs: pool}}},
	}, nil
}

// Do sends a request to path and decodes a JSON reply into out (if not nil).
func (k *Kube) Do(method, path, contentType string, body any, out any) error {
	var rd io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return err
		}
		rd = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, k.base+path, rd)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+k.token)
	req.Header.Set("Accept", "application/json")
	if contentType != "" {
		req.Header.Set("Content-Type", contentType)
	}
	resp, err := k.http.Do(req)
	if err != nil {
		return err
	}
	defer func() { _ = resp.Body.Close() }()
	data, _ := io.ReadAll(resp.Body)
	if resp.StatusCode >= 300 {
		return &APIError{Status: resp.StatusCode, Method: method, Path: path, Body: strings.TrimSpace(string(data))}
	}
	if out != nil {
		return json.Unmarshal(data, out)
	}
	return nil
}

// APIError is a non-2xx reply from the API server.
type APIError struct {
	Status       int
	Method, Path string
	Body         string
}

func (e *APIError) Error() string {
	return fmt.Sprintf("%s %s: HTTP %d: %s", e.Method, e.Path, e.Status, e.Body)
}

// Get reads an object.
func (k *Kube) Get(path string, out any) error { return k.Do("GET", path, "", nil, out) }

// MergePatch applies a JSON merge patch.
func (k *Kube) MergePatch(path string, patch any) error {
	return k.Do("PATCH", path, "application/merge-patch+json", patch, nil)
}

// Delete removes an object.
func (k *Kube) Delete(path string) error { return k.Do("DELETE", path, "", nil, nil) }

// NewKube is a client for the API server at base with a bearer token; tests
// point it at a fake server.
func NewKube(base, token string, client *http.Client) *Kube {
	return &Kube{base: base, token: token, http: client}
}

// Raw reads path and returns the reply body as it is (pod logs are text).
func (k *Kube) Raw(path string) ([]byte, error) {
	req, err := http.NewRequest("GET", k.base+path, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+k.token)
	resp, err := k.http.Do(req)
	if err != nil {
		return nil, err
	}
	defer func() { _ = resp.Body.Close() }()
	data, _ := io.ReadAll(resp.Body)
	if resp.StatusCode >= 300 {
		return nil, &APIError{Status: resp.StatusCode, Method: "GET", Path: path, Body: strings.TrimSpace(string(data))}
	}
	return data, nil
}

// watchTimeout bounds one watch request below the client's own timeout; a
// watch that sees no change ends then and the caller checks again.
const watchTimeout = 20 * time.Second

// AwaitChange returns after the next change to the object at path (a
// namespaced .../<resource>/<name>), when the watch times out after
// watchTimeout, or when ctx ends. It waits on a Kubernetes watch rather than
// a fixed sleep, so a waiter reacts as soon as the cluster changes.
func (k *Kube) AwaitChange(ctx context.Context, path string) error {
	dir, name := path[:strings.LastIndex(path, "/")], path[strings.LastIndex(path, "/")+1:]
	var o struct {
		Metadata struct {
			ResourceVersion string `json:"resourceVersion"`
		} `json:"metadata"`
	}
	q := url.Values{}
	q.Set("watch", "1")
	q.Set("fieldSelector", "metadata.name="+name)
	q.Set("timeoutSeconds", fmt.Sprint(int(watchTimeout.Seconds())))
	if err := k.Get(path, &o); err == nil && o.Metadata.ResourceVersion != "" {
		q.Set("resourceVersion", o.Metadata.ResourceVersion)
	}
	wctx, cancel := context.WithTimeout(ctx, watchTimeout+5*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(wctx, "GET", k.base+dir+"?"+q.Encode(), nil)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+k.token)
	resp, err := k.http.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return nil // a dropped watch is a cue to check again
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode >= 300 {
		data, _ := io.ReadAll(resp.Body)
		return &APIError{Status: resp.StatusCode, Method: "GET", Path: dir, Body: strings.TrimSpace(string(data))}
	}
	// One event (or the end of the watch) is enough: the caller re-reads.
	_, _ = bufio.NewReader(resp.Body).ReadBytes('\n')
	return ctx.Err()
}

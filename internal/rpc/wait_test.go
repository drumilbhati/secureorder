package rpc

import (
	"context"
	"testing"
	"time"

	"github.com/drumilbhati/secureorder/pkg/sequencing"
	pb "github.com/drumilbhati/secureorder/proto"
)

func TestSubmitTxAndWaitReturnsProcessingResult(t *testing.T) {
	queue := sequencing.NewTxQueue(2)
	defer queue.Close()
	server := NewServer(queue)
	defer server.Close()
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	resultCh := make(chan *pb.ProcessResult, 1)
	errCh := make(chan error, 1)
	go func() {
		result, err := server.SubmitTxAndWait(ctx, &pb.SubmitRequest{Ciphertext: []byte("sealed")})
		resultCh <- result
		errCh <- err
	}()
	batch, err := queue.DrainWait(ctx, 1)
	if err != nil {
		t.Fatal(err)
	}
	select {
	case <-resultCh:
		t.Fatal("returned before processing completed")
	default:
	}
	server.CompleteTx(batch[0].Ciphertext, &pb.ProcessResult{Processed: true, SequenceId: batch[0].ID, BatchCommitment: "proof"})
	result := <-resultCh
	if err := <-errCh; err != nil {
		t.Fatal(err)
	}
	if !result.Processed || result.SequenceId != batch[0].ID || result.BatchCommitment != "proof" {
		t.Fatalf("unexpected result: %+v", result)
	}
}

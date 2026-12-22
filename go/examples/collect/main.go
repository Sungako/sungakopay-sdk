// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

// Collects K10.00 in sandbox and waits for the result.
//
//	SUNGAKOPAY_API_KEY=... SUNGAKOPAY_API_SECRET=... go run ./examples/collect 260977123456
package main

import (
	"context"
	"fmt"
	"log"
	"os"
	"time"

	sungakopay "github.com/Sungako/sungakopay-sdk/go"
)

func main() {
	if len(os.Args) != 2 {
		log.Fatal("usage: collect <customer phone number>")
	}
	client, err := sungakopay.NewClient(sungakopay.Config{
		APIKey:      os.Getenv("SUNGAKOPAY_API_KEY"),
		APISecret:   os.Getenv("SUNGAKOPAY_API_SECRET"),
		Environment: sungakopay.Sandbox,
	})
	if err != nil {
		log.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
	defer cancel()

	category := sungakopay.PaymentRailCategory("mobile_money")
	rails, err := client.PaymentRails.List(ctx, &sungakopay.ListPaymentRailsParams{Category: &category})
	if err != nil || len(rails) == 0 {
		log.Fatalf("no mobile-money rail available: %v", err)
	}
	for _, r := range rails {
		fmt.Printf("rail %d %s (%s)\n", r.Id, r.Name, r.Code)
	}

	// Store the reference with your order before calling the API, and reuse it
	// if you have to retry.
	reference := fmt.Sprintf("EXAMPLE-%d", time.Now().Unix())
	tx, err := client.Transactions.Collect(ctx, sungakopay.CollectionRequest{
		Amount:          "10.00", // decimal string; "10.02" simulates a decline in sandbox
		CurrencyCode:    "ZMW",
		PaymentRailId:   int(rails[0].Id),
		PartyIdentifier: sungakopay.String(os.Args[1]),
		Reference:       reference,
	})
	if err != nil {
		log.Fatal(err)
	}
	fmt.Println("created", tx.Id, tx.Status)

	final, err := client.Transactions.WaitForFinal(ctx, tx.Id, sungakopay.WaitOptions{})
	if err != nil {
		log.Fatal(err)
	}
	fmt.Println("final status:", final.Status)
}

<?php

define('SUNGAKOPAY_WC_TESTING', true);
require __DIR__ . '/../sungakopay-woocommerce/includes/class-sungakopay-logic.php';

use PHPUnit\Framework\TestCase;

final class LogicTest extends TestCase
{
    public function testAmountsAreDecimalStrings(): void
    {
        $this->assertSame('250.00', SungakoPay_WC_Logic::amount('250'));
        $this->assertSame('250.50', SungakoPay_WC_Logic::amount('250.5'));
        $this->assertSame('0.10', SungakoPay_WC_Logic::amount('0.1'));
        $this->assertSame('1999.99', SungakoPay_WC_Logic::amount('1999.990'));
        $this->assertSame('7', SungakoPay_WC_Logic::amount('007', 0));
    }

    public function testAmountsRefuseToGuess(): void
    {
        foreach (['1,000.00', '1e3', '-5.00', '', '1.005'] as $bad) {
            try {
                SungakoPay_WC_Logic::amount($bad);
                $this->fail("accepted $bad");
            } catch (InvalidArgumentException $e) {
                $this->addToAssertionCount(1);
            }
        }
    }

    public function testReferencesAreStablePerAttempt(): void
    {
        $this->assertSame('WC-42-1', SungakoPay_WC_Logic::reference(42, 0));
        $this->assertSame('WC-42-2', SungakoPay_WC_Logic::reference(42, 2));
    }

    public function testPhoneNumbers(): void
    {
        $this->assertSame('260971234567', SungakoPay_WC_Logic::msisdn('097 123 4567'));
        $this->assertSame('260961234567', SungakoPay_WC_Logic::msisdn('+260 96 123 4567'));
        $this->assertSame('260771234567', SungakoPay_WC_Logic::msisdn('771234567'));
        $this->assertNull(SungakoPay_WC_Logic::msisdn('12345'));
    }

    public function testDecide(): void
    {
        $order = ['amount' => '250.00', 'currency' => 'ZMW', 'reference' => 'WC-42-1'];
        $tx = ['status' => 'successful', 'amount' => '250.00', 'currencyCode' => 'ZMW', 'reference' => 'wc-42-1'];
        $this->assertSame('complete', SungakoPay_WC_Logic::decide($order, $tx));
        $this->assertSame('review', SungakoPay_WC_Logic::decide($order, ['amount' => '25.00'] + $tx));
        $this->assertSame('review', SungakoPay_WC_Logic::decide($order, ['currencyCode' => 'USD'] + $tx));
        $this->assertSame('review', SungakoPay_WC_Logic::decide($order, ['reference' => 'WC-43-1'] + $tx));
        $this->assertSame('fail', SungakoPay_WC_Logic::decide($order, ['status' => 'failed'] + $tx));
        $this->assertSame('wait', SungakoPay_WC_Logic::decide($order, ['status' => 'pending'] + $tx));
    }

    public function testKeyEnvironment(): void
    {
        $this->assertTrue(SungakoPay_WC_Logic::keyMatchesEnvironment('an_sbox_x', 'sandbox'));
        $this->assertFalse(SungakoPay_WC_Logic::keyMatchesEnvironment('an_prod_x', 'sandbox'));
        $this->assertFalse(SungakoPay_WC_Logic::keyMatchesEnvironment('an_sbox_x', 'production'));
        $this->assertTrue(SungakoPay_WC_Logic::keyMatchesEnvironment('an_prod_x', 'production'));
    }
}

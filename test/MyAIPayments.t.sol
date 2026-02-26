// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/MyAIPayments.sol";

// ── Minimal ERC-20 mock ──────────────────────────────────────────────────────
contract MockMYAI {
    string  public name     = "MyAI Token";
    string  public symbol   = "MYAI";
    uint8   public decimals = 18;
    uint256 public totalSupply;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply    += amount;
        emit Transfer(address(0), to, amount);
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "insufficient balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to]         += amount;
        emit Transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount,          "insufficient balance");
        require(allowance[from][msg.sender] >= amount, "insufficient allowance");
        allowance[from][msg.sender] -= amount;
        balanceOf[from]             -= amount;
        balanceOf[to]               += amount;
        emit Transfer(from, to, amount);
        return true;
    }
}

// ── Test contract ────────────────────────────────────────────────────────────
contract MyAIPaymentsTest is Test {
    MockMYAI      myai;
    MyAIPayments  payments;

    address owner     = address(this);
    address operator  = makeAddr("operator");
    address treasury  = makeAddr("treasury");
    address consumer  = makeAddr("consumer");
    address provider  = makeAddr("provider");
    address stranger  = makeAddr("stranger");

    bytes32 constant JOB_A = keccak256("job-a");
    bytes32 constant JOB_B = keccak256("job-b");

    uint256 constant DEPOSIT_AMOUNT = 100 ether;  // 100 MYAI
    uint256 constant JOB_PRICE      = 5 ether;    // 5 MYAI per job

    function setUp() public {
        myai     = new MockMYAI();
        payments = new MyAIPayments(address(myai), operator, treasury);

        // Fund consumer
        myai.mint(consumer, DEPOSIT_AMOUNT);
        vm.prank(consumer);
        myai.approve(address(payments), type(uint256).max);
    }

    // ── Deposit ──────────────────────────────────────────────────────────────

    function test_deposit() public {
        vm.prank(consumer);
        payments.deposit(DEPOSIT_AMOUNT);

        assertEq(payments.credits(consumer),       DEPOSIT_AMOUNT);
        assertEq(myai.balanceOf(address(payments)), DEPOSIT_AMOUNT);
    }

    function test_deposit_zero_reverts() public {
        vm.prank(consumer);
        vm.expectRevert(MyAIPayments.InvalidAmount.selector);
        payments.deposit(0);
    }

    function test_withdrawCredits() public {
        vm.startPrank(consumer);
        payments.deposit(DEPOSIT_AMOUNT);
        payments.withdrawCredits(DEPOSIT_AMOUNT / 2);
        vm.stopPrank();

        assertEq(payments.credits(consumer), DEPOSIT_AMOUNT / 2);
        assertEq(myai.balanceOf(consumer),   DEPOSIT_AMOUNT / 2);
    }

    function test_withdrawCredits_insufficient_reverts() public {
        vm.startPrank(consumer);
        payments.deposit(DEPOSIT_AMOUNT);
        vm.expectRevert();
        payments.withdrawCredits(DEPOSIT_AMOUNT + 1);
        vm.stopPrank();
    }

    // ── Escrow ───────────────────────────────────────────────────────────────

    function test_escrowJob() public {
        vm.prank(consumer);
        payments.deposit(DEPOSIT_AMOUNT);

        vm.prank(operator);
        payments.escrowJob(JOB_A, consumer, JOB_PRICE);

        assertEq(payments.credits(consumer), DEPOSIT_AMOUNT - JOB_PRICE);

        MyAIPayments.Job memory job = payments.getJob(JOB_A);
        assertEq(job.consumer, consumer);
        assertEq(job.payment,  JOB_PRICE);
        assertEq(uint(job.status), uint(MyAIPayments.JobStatus.Escrowed));
    }

    function test_escrowJob_only_operator() public {
        vm.prank(consumer);
        payments.deposit(DEPOSIT_AMOUNT);

        vm.prank(stranger);
        vm.expectRevert(MyAIPayments.Unauthorized.selector);
        payments.escrowJob(JOB_A, consumer, JOB_PRICE);
    }

    function test_escrowJob_insufficient_credits_reverts() public {
        vm.prank(consumer);
        payments.deposit(1 ether);

        vm.prank(operator);
        vm.expectRevert();
        payments.escrowJob(JOB_A, consumer, JOB_PRICE);
    }

    function test_escrowJob_duplicate_reverts() public {
        vm.prank(consumer);
        payments.deposit(DEPOSIT_AMOUNT);

        vm.startPrank(operator);
        payments.escrowJob(JOB_A, consumer, JOB_PRICE);
        vm.expectRevert();
        payments.escrowJob(JOB_A, consumer, JOB_PRICE);
        vm.stopPrank();
    }

    // ── Complete ─────────────────────────────────────────────────────────────

    function test_completeJob() public {
        vm.prank(consumer);
        payments.deposit(DEPOSIT_AMOUNT);

        vm.startPrank(operator);
        payments.escrowJob(JOB_A, consumer, JOB_PRICE);
        payments.completeJob(JOB_A, provider);
        vm.stopPrank();

        uint256 expectedFee    = (JOB_PRICE * 2000) / 10_000; // 20%
        uint256 expectedPayout = JOB_PRICE - expectedFee;      // 80%

        assertEq(payments.earnings(provider),    expectedPayout);
        assertEq(myai.balanceOf(treasury),       expectedFee);

        MyAIPayments.Job memory job = payments.getJob(JOB_A);
        assertEq(job.provider, provider);
        assertEq(uint(job.status), uint(MyAIPayments.JobStatus.Completed));
    }

    function test_completeJob_only_operator() public {
        vm.prank(consumer);
        payments.deposit(DEPOSIT_AMOUNT);

        vm.prank(operator);
        payments.escrowJob(JOB_A, consumer, JOB_PRICE);

        vm.prank(stranger);
        vm.expectRevert(MyAIPayments.Unauthorized.selector);
        payments.completeJob(JOB_A, provider);
    }

    function test_completeJob_not_escrowed_reverts() public {
        vm.prank(operator);
        vm.expectRevert();
        payments.completeJob(JOB_A, provider);
    }

    // ── Refund ───────────────────────────────────────────────────────────────

    function test_refundJob() public {
        vm.prank(consumer);
        payments.deposit(DEPOSIT_AMOUNT);

        vm.startPrank(operator);
        payments.escrowJob(JOB_A, consumer, JOB_PRICE);
        payments.refundJob(JOB_A);
        vm.stopPrank();

        // Credits restored
        assertEq(payments.credits(consumer), DEPOSIT_AMOUNT);

        MyAIPayments.Job memory job = payments.getJob(JOB_A);
        assertEq(uint(job.status), uint(MyAIPayments.JobStatus.Refunded));
    }

    function test_refundJob_completed_reverts() public {
        vm.prank(consumer);
        payments.deposit(DEPOSIT_AMOUNT);

        vm.startPrank(operator);
        payments.escrowJob(JOB_A, consumer, JOB_PRICE);
        payments.completeJob(JOB_A, provider);
        vm.expectRevert();
        payments.refundJob(JOB_A);
        vm.stopPrank();
    }

    // ── Provider withdraw ────────────────────────────────────────────────────

    function test_withdraw() public {
        vm.prank(consumer);
        payments.deposit(DEPOSIT_AMOUNT);

        vm.startPrank(operator);
        payments.escrowJob(JOB_A, consumer, JOB_PRICE);
        payments.completeJob(JOB_A, provider);
        vm.stopPrank();

        uint256 expectedPayout = JOB_PRICE - (JOB_PRICE * 2000 / 10_000);

        vm.prank(provider);
        payments.withdraw();

        assertEq(myai.balanceOf(provider),    expectedPayout);
        assertEq(payments.earnings(provider), 0);
    }

    function test_withdraw_nothing_reverts() public {
        vm.prank(provider);
        vm.expectRevert(MyAIPayments.NothingToWithdraw.selector);
        payments.withdraw();
    }

    // ── Multiple jobs ────────────────────────────────────────────────────────

    function test_multiple_jobs_accumulate_earnings() public {
        vm.prank(consumer);
        payments.deposit(DEPOSIT_AMOUNT);

        vm.startPrank(operator);
        payments.escrowJob(JOB_A, consumer, JOB_PRICE);
        payments.completeJob(JOB_A, provider);
        payments.escrowJob(JOB_B, consumer, JOB_PRICE);
        payments.completeJob(JOB_B, provider);
        vm.stopPrank();

        uint256 payout = JOB_PRICE - (JOB_PRICE * 2000 / 10_000);
        assertEq(payments.earnings(provider), payout * 2);
    }

    // ── Admin ────────────────────────────────────────────────────────────────

    function test_setOperator() public {
        payments.setOperator(stranger);
        assertEq(payments.operator(), stranger);
    }

    function test_setOperator_only_owner() public {
        vm.prank(stranger);
        vm.expectRevert(MyAIPayments.Unauthorized.selector);
        payments.setOperator(stranger);
    }

    function test_setPlatformFee() public {
        payments.setPlatformFee(1500); // 15%
        assertEq(payments.platformFeeBps(), 1500);
    }

    function test_setPlatformFee_too_high_reverts() public {
        vm.expectRevert(MyAIPayments.FeeTooHigh.selector);
        payments.setPlatformFee(5001);
    }

    function test_setTreasury() public {
        payments.setTreasury(stranger);
        assertEq(payments.treasury(), stranger);
    }

    // ── getBalance helper ────────────────────────────────────────────────────

    function test_getBalance() public {
        vm.prank(consumer);
        payments.deposit(DEPOSIT_AMOUNT);

        vm.startPrank(operator);
        payments.escrowJob(JOB_A, consumer, JOB_PRICE);
        payments.completeJob(JOB_A, provider);
        vm.stopPrank();

        (uint256 cCredits, uint256 cEarnings) = payments.getBalance(consumer);
        (uint256 pCredits, uint256 pEarnings) = payments.getBalance(provider);

        assertEq(cCredits,  DEPOSIT_AMOUNT - JOB_PRICE);
        assertEq(cEarnings, 0);
        assertEq(pCredits,  0);
        assertEq(pEarnings, JOB_PRICE - (JOB_PRICE * 2000 / 10_000));
    }
}

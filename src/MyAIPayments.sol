// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title MyAIPayments
 * @notice Escrow contract for the MyAI distributed GPU compute marketplace.
 *
 * Flow:
 *   1. Consumer calls deposit() to lock MYAI as credits.
 *   2. Coordinator calls escrowJob() when a job is submitted — deducts from credits.
 *   3. Coordinator calls completeJob() when inference finishes — pays provider 80%, treasury 20%.
 *   4. Provider calls withdraw() any time to pull earned MYAI.
 *   5. Consumer calls withdrawCredits() to reclaim unused credits.
 *
 * The `operator` role is held by the MyAI coordinator backend.
 * Only the operator can call escrowJob / completeJob / refundJob.
 */

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

contract MyAIPayments {
    // ── State ─────────────────────────────────────────────────────────────

    IERC20  public immutable myai;
    address public owner;
    address public operator;    // coordinator backend
    address public treasury;

    uint256 public platformFeeBps = 2000; // 20% in basis points

    // consumer wallet → MYAI credit balance (deposited, not yet escrowed)
    mapping(address => uint256) public credits;

    // provider wallet → claimable MYAI earnings
    mapping(address => uint256) public earnings;

    // jobId → Job struct
    mapping(bytes32 => Job) public jobs;

    // ── Types ─────────────────────────────────────────────────────────────

    enum JobStatus { None, Escrowed, Completed, Refunded }

    struct Job {
        address consumer;
        address provider;   // set on completion
        uint256 payment;    // MYAI amount escrowed
        JobStatus status;
    }

    // ── Events ────────────────────────────────────────────────────────────

    event Deposited(address indexed consumer, uint256 amount);
    event CreditsWithdrawn(address indexed consumer, uint256 amount);
    event JobEscrowed(bytes32 indexed jobId, address indexed consumer, uint256 payment);
    event JobCompleted(bytes32 indexed jobId, address indexed provider, uint256 payout, uint256 fee);
    event JobRefunded(bytes32 indexed jobId, address indexed consumer, uint256 amount);
    event EarningsWithdrawn(address indexed provider, uint256 amount);
    event OperatorUpdated(address indexed oldOperator, address indexed newOperator);
    event TreasuryUpdated(address indexed oldTreasury, address indexed newTreasury);
    event PlatformFeeUpdated(uint256 oldBps, uint256 newBps);

    // ── Errors ────────────────────────────────────────────────────────────

    error Unauthorized();
    error InsufficientCredits(uint256 available, uint256 required);
    error InvalidJobStatus(bytes32 jobId, JobStatus current, JobStatus expected);
    error InvalidAmount();
    error InvalidAddress();
    error NothingToWithdraw();
    error FeeTooHigh();
    error TransferFailed();

    // ── Modifiers ─────────────────────────────────────────────────────────

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized();
        _;
    }

    modifier onlyOperator() {
        if (msg.sender != operator && msg.sender != owner) revert Unauthorized();
        _;
    }

    // ── Constructor ───────────────────────────────────────────────────────

    constructor(address _myai, address _operator, address _treasury) {
        if (_myai == address(0) || _operator == address(0) || _treasury == address(0))
            revert InvalidAddress();

        myai      = IERC20(_myai);
        owner     = msg.sender;
        operator  = _operator;
        treasury  = _treasury;
    }

    // ── Consumer functions ────────────────────────────────────────────────

    /**
     * @notice Deposit MYAI tokens as compute credits.
     * @dev Caller must have approved this contract for `amount` MYAI first.
     */
    function deposit(uint256 amount) external {
        if (amount == 0) revert InvalidAmount();
        bool ok = myai.transferFrom(msg.sender, address(this), amount);
        if (!ok) revert TransferFailed();
        credits[msg.sender] += amount;
        emit Deposited(msg.sender, amount);
    }

    /**
     * @notice Withdraw unused MYAI credits back to your wallet.
     */
    function withdrawCredits(uint256 amount) external {
        if (amount == 0) revert InvalidAmount();
        if (credits[msg.sender] < amount)
            revert InsufficientCredits(credits[msg.sender], amount);

        credits[msg.sender] -= amount;
        bool ok = myai.transfer(msg.sender, amount);
        if (!ok) revert TransferFailed();
        emit CreditsWithdrawn(msg.sender, amount);
    }

    // ── Operator functions (coordinator) ──────────────────────────────────

    /**
     * @notice Lock MYAI from a consumer's credits for a specific job.
     * @dev Called by the coordinator when a job is submitted.
     */
    function escrowJob(
        bytes32 jobId,
        address consumer,
        uint256 payment
    ) external onlyOperator {
        if (payment == 0) revert InvalidAmount();
        if (consumer == address(0)) revert InvalidAddress();
        if (jobs[jobId].status != JobStatus.None)
            revert InvalidJobStatus(jobId, jobs[jobId].status, JobStatus.None);
        if (credits[consumer] < payment)
            revert InsufficientCredits(credits[consumer], payment);

        credits[consumer] -= payment;
        jobs[jobId] = Job({
            consumer: consumer,
            provider: address(0),
            payment:  payment,
            status:   JobStatus.Escrowed
        });

        emit JobEscrowed(jobId, consumer, payment);
    }

    /**
     * @notice Mark a job as complete and credit the provider.
     * @dev Called by the coordinator after inference result is received.
     *      80% goes to provider earnings, 20% to treasury.
     */
    function completeJob(bytes32 jobId, address provider) external onlyOperator {
        if (provider == address(0)) revert InvalidAddress();

        Job storage job = jobs[jobId];
        if (job.status != JobStatus.Escrowed)
            revert InvalidJobStatus(jobId, job.status, JobStatus.Escrowed);

        job.provider = provider;
        job.status   = JobStatus.Completed;

        uint256 fee    = (job.payment * platformFeeBps) / 10_000;
        uint256 payout = job.payment - fee;

        earnings[provider] += payout;

        if (fee > 0) {
            bool ok = myai.transfer(treasury, fee);
            if (!ok) revert TransferFailed();
        }

        emit JobCompleted(jobId, provider, payout, fee);
    }

    /**
     * @notice Refund a job's escrowed payment back to the consumer.
     * @dev Called by the coordinator when a job fails or times out.
     */
    function refundJob(bytes32 jobId) external onlyOperator {
        Job storage job = jobs[jobId];
        if (job.status != JobStatus.Escrowed)
            revert InvalidJobStatus(jobId, job.status, JobStatus.Escrowed);

        job.status = JobStatus.Refunded;
        credits[job.consumer] += job.payment;

        emit JobRefunded(jobId, job.consumer, job.payment);
    }

    // ── Provider functions ────────────────────────────────────────────────

    /**
     * @notice Withdraw all earned MYAI to the caller's wallet.
     */
    function withdraw() external {
        uint256 amount = earnings[msg.sender];
        if (amount == 0) revert NothingToWithdraw();

        earnings[msg.sender] = 0;
        bool ok = myai.transfer(msg.sender, amount);
        if (!ok) revert TransferFailed();

        emit EarningsWithdrawn(msg.sender, amount);
    }

    // ── View helpers ──────────────────────────────────────────────────────

    function getJob(bytes32 jobId) external view returns (Job memory) {
        return jobs[jobId];
    }

    function getBalance(address account) external view returns (
        uint256 creditBalance,
        uint256 earningsBalance
    ) {
        return (credits[account], earnings[account]);
    }

    // ── Admin ─────────────────────────────────────────────────────────────

    function setOperator(address newOperator) external onlyOwner {
        if (newOperator == address(0)) revert InvalidAddress();
        emit OperatorUpdated(operator, newOperator);
        operator = newOperator;
    }

    function setTreasury(address newTreasury) external onlyOwner {
        if (newTreasury == address(0)) revert InvalidAddress();
        emit TreasuryUpdated(treasury, newTreasury);
        treasury = newTreasury;
    }

    function setPlatformFee(uint256 newBps) external onlyOwner {
        if (newBps > 5000) revert FeeTooHigh();  // max 50%
        emit PlatformFeeUpdated(platformFeeBps, newBps);
        platformFeeBps = newBps;
    }

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert InvalidAddress();
        owner = newOwner;
    }
}

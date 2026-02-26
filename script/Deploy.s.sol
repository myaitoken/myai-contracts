// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Script.sol";
import "../src/MyAIPayments.sol";

contract Deploy is Script {
    // Base mainnet MYAI token
    address constant MYAI_MAINNET = 0xaff22cC20434ce43b3EA10Efe10E9360390d327c;

    // Base Sepolia — deploy a mock MYAI (no real token on testnet)
    // Set MYAI_TESTNET after deploying MockMYAI separately, or use the address below
    address constant MYAI_TESTNET = address(0); // fill in after mock deploy

    function run() external {
        uint256 deployerPk = vm.envUint("PRIVATE_KEY");
        address deployer   = vm.addr(deployerPk);
        address operator   = vm.envOr("OPERATOR_ADDRESS",  deployer); // coordinator wallet
        address treasury   = vm.envOr("TREASURY_ADDRESS",  deployer); // treasury wallet

        bool isTestnet = block.chainid == 84532; // Base Sepolia

        address myaiAddr;
        if (isTestnet) {
            // On testnet, deploy a mock MYAI token
            vm.startBroadcast(deployerPk);
            MockMYAI mock = new MockMYAI();
            myaiAddr = address(mock);
            console2.log("MockMYAI deployed at:", myaiAddr);
        } else {
            myaiAddr = MYAI_MAINNET;
            vm.startBroadcast(deployerPk);
        }

        MyAIPayments payments = new MyAIPayments(myaiAddr, operator, treasury);
        console2.log("MyAIPayments deployed at:", address(payments));
        console2.log("  MYAI token:  ", myaiAddr);
        console2.log("  Operator:    ", operator);
        console2.log("  Treasury:    ", treasury);
        console2.log("  Chain ID:    ", block.chainid);

        vm.stopBroadcast();
    }
}

// Minimal mock for testnet deploy
contract MockMYAI {
    string  public name     = "MyAI Token (Testnet)";
    string  public symbol   = "MYAI";
    uint8   public decimals = 18;
    uint256 public totalSupply;
    address public owner;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    constructor() { owner = msg.sender; }

    function mint(address to, uint256 amount) external {
        require(msg.sender == owner, "not owner");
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
        require(balanceOf[from] >= amount,             "insufficient balance");
        require(allowance[from][msg.sender] >= amount, "insufficient allowance");
        allowance[from][msg.sender] -= amount;
        balanceOf[from]             -= amount;
        balanceOf[to]               += amount;
        emit Transfer(from, to, amount);
        return true;
    }
}

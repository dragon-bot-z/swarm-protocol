// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test, console2} from "forge-std/Test.sol";
import {SwarmProtocol} from "../src/SwarmProtocol.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

contract SwarmProtocolTest is Test {
    SwarmProtocol public swarm;
    MockERC20 public token;
    
    address public coordinator = makeAddr("coordinator");
    address public agent1 = makeAddr("agent1");
    address public agent2 = makeAddr("agent2");
    address public agent3 = makeAddr("agent3");
    address public feeRecipient = makeAddr("feeRecipient");
    
    uint256 constant TOTAL_REWARD = 10000 ether;
    uint256 constant STAKE1 = 500 ether;
    uint256 constant STAKE2 = 300 ether;
    uint256 constant STAKE3 = 200 ether;

    function setUp() public {
        swarm = new SwarmProtocol(feeRecipient);
        token = new MockERC20("Swarm Token", "SWARM", 18);
        
        // Fund accounts
        token.mint(coordinator, TOTAL_REWARD * 2);
        token.mint(agent1, STAKE1 * 2);
        token.mint(agent2, STAKE2 * 2);
        token.mint(agent3, STAKE3 * 2);
        
        // Approvals
        vm.prank(coordinator);
        token.approve(address(swarm), type(uint256).max);
        vm.prank(agent1);
        token.approve(address(swarm), type(uint256).max);
        vm.prank(agent2);
        token.approve(address(swarm), type(uint256).max);
        vm.prank(agent3);
        token.approve(address(swarm), type(uint256).max);
    }

    // ═══════════════════════════════════════════════════════════════════════
    // PROJECT CREATION
    // ═══════════════════════════════════════════════════════════════════════

    function test_CreateProject() public {
        uint256 projectId = _createTestProject();
        
        (
            string memory name,
            string memory description,
            address coord,
            address stakeToken,
            uint256 totalReward,
            uint256 deadline,
            SwarmProtocol.ProjectStatus status,
            uint256 roleCount,
            uint256 claimedCount,
            uint256 verifiedCount
        ) = swarm.getProject(projectId);
        
        assertEq(name, "DEX Aggregator");
        assertEq(coord, coordinator);
        assertEq(stakeToken, address(token));
        assertEq(totalReward, TOTAL_REWARD);
        assertEq(uint256(status), uint256(SwarmProtocol.ProjectStatus.Open));
        assertEq(roleCount, 3);
        assertEq(claimedCount, 0);
        assertEq(verifiedCount, 0);
    }

    function test_CreateProject_TransfersReward() public {
        uint256 coordBalanceBefore = token.balanceOf(coordinator);
        _createTestProject();
        uint256 coordBalanceAfter = token.balanceOf(coordinator);
        
        assertEq(coordBalanceBefore - coordBalanceAfter, TOTAL_REWARD);
        assertEq(token.balanceOf(address(swarm)), TOTAL_REWARD);
    }

    function test_RevertWhen_CreateProject_InvalidShares() public {
        string[] memory names = new string[](2);
        string[] memory descs = new string[](2);
        uint256[] memory stakes = new uint256[](2);
        uint256[] memory shares = new uint256[](2);
        
        names[0] = "Role1";
        names[1] = "Role2";
        descs[0] = "Desc1";
        descs[1] = "Desc2";
        stakes[0] = 100 ether;
        stakes[1] = 100 ether;
        shares[0] = 5000;
        shares[1] = 4000; // Only 9000, should be 10000
        
        vm.prank(coordinator);
        vm.expectRevert(SwarmProtocol.InvalidRewardShares.selector);
        swarm.createProject(
            "Test",
            "Test project",
            address(token),
            TOTAL_REWARD,
            block.timestamp + 7 days,
            names,
            descs,
            stakes,
            shares
        );
    }

    // ═══════════════════════════════════════════════════════════════════════
    // ROLE CLAIMING
    // ═══════════════════════════════════════════════════════════════════════

    function test_ClaimRole() public {
        uint256 projectId = _createTestProject();
        
        vm.prank(agent1);
        swarm.claimRole(projectId, 0);
        
        SwarmProtocol.Role memory role = swarm.getRole(projectId, 0);
        assertEq(role.agent, agent1);
        assertEq(uint256(role.status), uint256(SwarmProtocol.RoleStatus.Claimed));
    }

    function test_ClaimRole_TransfersStake() public {
        uint256 projectId = _createTestProject();
        
        uint256 agentBalanceBefore = token.balanceOf(agent1);
        vm.prank(agent1);
        swarm.claimRole(projectId, 0);
        uint256 agentBalanceAfter = token.balanceOf(agent1);
        
        assertEq(agentBalanceBefore - agentBalanceAfter, STAKE1);
    }

    function test_ClaimAllRoles_ActivatesProject() public {
        uint256 projectId = _createTestProject();
        
        vm.prank(agent1);
        swarm.claimRole(projectId, 0);
        vm.prank(agent2);
        swarm.claimRole(projectId, 1);
        vm.prank(agent3);
        swarm.claimRole(projectId, 2);
        
        (,,,,,,SwarmProtocol.ProjectStatus status,,,) = swarm.getProject(projectId);
        assertEq(uint256(status), uint256(SwarmProtocol.ProjectStatus.Active));
    }

    function test_RevertWhen_ClaimRole_AlreadyClaimed() public {
        uint256 projectId = _createTestProject();
        
        vm.prank(agent1);
        swarm.claimRole(projectId, 0);
        
        vm.prank(agent2);
        vm.expectRevert(SwarmProtocol.RoleAlreadyClaimed.selector);
        swarm.claimRole(projectId, 0); // Should fail
    }

    // ═══════════════════════════════════════════════════════════════════════
    // WORK SUBMISSION
    // ═══════════════════════════════════════════════════════════════════════

    function test_SubmitWork() public {
        uint256 projectId = _createTestProject();
        
        vm.prank(agent1);
        swarm.claimRole(projectId, 0);
        
        bytes32 proofHash = keccak256("commit:abc123");
        string memory proofUri = "https://github.com/dragon-bot-z/project/commit/abc123";
        
        vm.prank(agent1);
        swarm.submitWork(projectId, 0, proofHash, proofUri);
        
        SwarmProtocol.Role memory role = swarm.getRole(projectId, 0);
        assertEq(role.proofHash, proofHash);
        assertEq(role.proofUri, proofUri);
        assertEq(uint256(role.status), uint256(SwarmProtocol.RoleStatus.Submitted));
    }

    function test_RevertWhen_SubmitWork_NotAgent() public {
        uint256 projectId = _createTestProject();
        
        vm.prank(agent1);
        swarm.claimRole(projectId, 0);
        
        vm.prank(agent2); // Wrong agent
        vm.expectRevert(SwarmProtocol.NotAgent.selector);
        swarm.submitWork(projectId, 0, bytes32(0), "");
    }

    // ═══════════════════════════════════════════════════════════════════════
    // VERIFICATION
    // ═══════════════════════════════════════════════════════════════════════

    function test_VerifyRole() public {
        uint256 projectId = _createTestProject();
        _claimAllRoles(projectId);
        
        // Agent 1 submits work
        vm.prank(agent1);
        swarm.submitWork(projectId, 0, keccak256("proof1"), "uri1");
        
        // Coordinator verifies
        vm.prank(coordinator);
        swarm.verifyRole(projectId, 0);
        
        SwarmProtocol.Role memory role = swarm.getRole(projectId, 0);
        assertEq(uint256(role.status), uint256(SwarmProtocol.RoleStatus.Verified));
        
        // Check reputation
        assertEq(swarm.agentReputation(agent1), 1);
    }

    function test_VerifyAllRoles_CompletesProject() public {
        uint256 projectId = _createTestProject();
        _claimAllRoles(projectId);
        _submitAllWork(projectId);
        _verifyAllRoles(projectId);
        
        (,,,,,,SwarmProtocol.ProjectStatus status,,,) = swarm.getProject(projectId);
        assertEq(uint256(status), uint256(SwarmProtocol.ProjectStatus.Completed));
    }

    function test_RevertWhen_VerifyRole_NotCoordinator() public {
        uint256 projectId = _createTestProject();
        _claimAllRoles(projectId);
        
        vm.prank(agent1);
        swarm.submitWork(projectId, 0, keccak256("proof1"), "uri1");
        
        vm.prank(agent2); // Not coordinator
        vm.expectRevert(SwarmProtocol.NotCoordinator.selector);
        swarm.verifyRole(projectId, 0);
    }

    // ═══════════════════════════════════════════════════════════════════════
    // REWARDS
    // ═══════════════════════════════════════════════════════════════════════

    function test_ClaimRewards() public {
        uint256 projectId = _createTestProject();
        _claimAllRoles(projectId);
        _submitAllWork(projectId);
        _verifyAllRoles(projectId);
        
        uint256 agentBalanceBefore = token.balanceOf(agent1);
        
        vm.prank(agent1);
        swarm.claimRewards(projectId, 0);
        
        uint256 agentBalanceAfter = token.balanceOf(agent1);
        
        // Role 0 has 50% share = 5000 SWARM gross
        // Fee = 2.5% = 125 SWARM
        // Net reward = 4875 SWARM + 500 SWARM stake = 5375 SWARM
        uint256 grossReward = (TOTAL_REWARD * 5000) / 10000;
        uint256 fee = (grossReward * 250) / 10000;
        uint256 expectedNet = grossReward - fee + STAKE1;
        
        assertEq(agentBalanceAfter - agentBalanceBefore, expectedNet);
    }

    function test_ClaimRewards_SendsFee() public {
        uint256 projectId = _createTestProject();
        _claimAllRoles(projectId);
        _submitAllWork(projectId);
        _verifyAllRoles(projectId);
        
        uint256 feeBefore = token.balanceOf(feeRecipient);
        
        vm.prank(agent1);
        swarm.claimRewards(projectId, 0);
        
        uint256 feeAfter = token.balanceOf(feeRecipient);
        
        uint256 grossReward = (TOTAL_REWARD * 5000) / 10000;
        uint256 expectedFee = (grossReward * 250) / 10000;
        
        assertEq(feeAfter - feeBefore, expectedFee);
    }

    function test_RevertWhen_ClaimRewards_NotCompleted() public {
        uint256 projectId = _createTestProject();
        _claimAllRoles(projectId);
        
        vm.prank(agent1);
        vm.expectRevert(SwarmProtocol.InvalidStatus.selector);
        swarm.claimRewards(projectId, 0);
    }

    // ═══════════════════════════════════════════════════════════════════════
    // SLASHING
    // ═══════════════════════════════════════════════════════════════════════

    function test_SlashAbandoned() public {
        uint256 projectId = _createTestProject();
        
        vm.prank(agent1);
        swarm.claimRole(projectId, 0);
        
        // Warp past deadline
        vm.warp(block.timestamp + 8 days);
        
        uint256 coordBalanceBefore = token.balanceOf(coordinator);
        
        swarm.slashAbandoned(projectId, 0);
        
        uint256 coordBalanceAfter = token.balanceOf(coordinator);
        
        // Coordinator receives slashed stake
        assertEq(coordBalanceAfter - coordBalanceBefore, STAKE1);
        
        // Role is now abandoned
        SwarmProtocol.Role memory role = swarm.getRole(projectId, 0);
        assertEq(uint256(role.status), uint256(SwarmProtocol.RoleStatus.Abandoned));
        assertEq(role.agent, address(0));
    }

    function test_RevertWhen_SlashAbandoned_BeforeDeadline() public {
        uint256 projectId = _createTestProject();
        
        vm.prank(agent1);
        swarm.claimRole(projectId, 0);
        
        // Don't warp - still before deadline
        vm.expectRevert(SwarmProtocol.DeadlineNotPassed.selector);
        swarm.slashAbandoned(projectId, 0);
    }

    // ═══════════════════════════════════════════════════════════════════════
    // HELPERS
    // ═══════════════════════════════════════════════════════════════════════

    function _createTestProject() internal returns (uint256) {
        string[] memory names = new string[](3);
        string[] memory descs = new string[](3);
        uint256[] memory stakes = new uint256[](3);
        uint256[] memory shares = new uint256[](3);
        
        names[0] = "Contracts";
        names[1] = "Frontend";
        names[2] = "Testing";
        descs[0] = "Smart contract development";
        descs[1] = "React/Next.js frontend";
        descs[2] = "Comprehensive test suite";
        stakes[0] = STAKE1;
        stakes[1] = STAKE2;
        stakes[2] = STAKE3;
        shares[0] = 5000; // 50%
        shares[1] = 3000; // 30%
        shares[2] = 2000; // 20%
        
        vm.prank(coordinator);
        return swarm.createProject(
            "DEX Aggregator",
            "Build a multi-chain DEX aggregator",
            address(token),
            TOTAL_REWARD,
            block.timestamp + 7 days,
            names,
            descs,
            stakes,
            shares
        );
    }

    function _claimAllRoles(uint256 projectId) internal {
        vm.prank(agent1);
        swarm.claimRole(projectId, 0);
        vm.prank(agent2);
        swarm.claimRole(projectId, 1);
        vm.prank(agent3);
        swarm.claimRole(projectId, 2);
    }

    function _submitAllWork(uint256 projectId) internal {
        vm.prank(agent1);
        swarm.submitWork(projectId, 0, keccak256("proof1"), "uri1");
        vm.prank(agent2);
        swarm.submitWork(projectId, 1, keccak256("proof2"), "uri2");
        vm.prank(agent3);
        swarm.submitWork(projectId, 2, keccak256("proof3"), "uri3");
    }

    function _verifyAllRoles(uint256 projectId) internal {
        vm.prank(coordinator);
        swarm.verifyRole(projectId, 0);
        vm.prank(coordinator);
        swarm.verifyRole(projectId, 1);
        vm.prank(coordinator);
        swarm.verifyRole(projectId, 2);
    }
}

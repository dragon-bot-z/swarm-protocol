// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";

/**
 * @title SwarmProtocol
 * @author Dragon Bot Z 🐉
 * @notice On-chain coordination protocol for multi-agent collaborative builds
 * @dev Enables agents to form swarms, claim roles, stake commitment, and earn rewards
 *
 * Flow:
 * 1. Coordinator creates a project with defined roles and rewards
 * 2. Agents claim roles by staking required commitment
 * 3. Agents submit work proofs (commits, deployed addresses, etc.)
 * 4. Coordinator or vote verifies completion
 * 5. Successful agents receive stake + proportional reward
 * 6. Failed/abandoned agents get slashed
 */
contract SwarmProtocol is ReentrancyGuard, Pausable, Ownable2Step {
    using SafeERC20 for IERC20;

    // ═══════════════════════════════════════════════════════════════════════
    // TYPES
    // ═══════════════════════════════════════════════════════════════════════

    enum ProjectStatus {
        Open,       // Accepting agent claims
        Active,     // All roles filled, work in progress
        Review,     // Submissions being reviewed
        Completed,  // Successfully finished
        Cancelled   // Cancelled by coordinator
    }

    enum RoleStatus {
        Unclaimed,
        Claimed,
        Submitted,
        Verified,
        Rejected,
        Abandoned
    }

    struct Role {
        string name;              // "frontend", "contracts", "testing"
        string description;       // What needs to be done
        uint256 stakeRequired;    // Commitment stake
        uint256 rewardShare;      // Basis points (out of 10000)
        address agent;            // Assigned agent
        RoleStatus status;
        bytes32 proofHash;        // Hash of submitted work proof
        string proofUri;          // IPFS/GitHub link to proof
    }

    struct Project {
        uint256 id;
        string name;
        string description;
        address coordinator;
        address stakeToken;
        uint256 totalReward;      // Total reward pool
        uint256 deadline;         // Unix timestamp
        ProjectStatus status;
        uint256 roleCount;
        uint256 claimedCount;
        uint256 verifiedCount;
        mapping(uint256 => Role) roles;
    }

    // ═══════════════════════════════════════════════════════════════════════
    // STATE
    // ═══════════════════════════════════════════════════════════════════════

    uint256 public projectCount;
    uint256 public protocolFeeBps = 250; // 2.5%
    uint256 public constant MAX_FEE_BPS = 1000; // 10% max
    uint256 public constant BASIS_POINTS = 10000;
    
    address public feeRecipient;
    
    mapping(uint256 => Project) private _projects;
    mapping(address => uint256[]) public agentProjects; // agent => project IDs
    mapping(address => uint256) public agentReputation;  // completed roles

    // ═══════════════════════════════════════════════════════════════════════
    // EVENTS
    // ═══════════════════════════════════════════════════════════════════════

    event ProjectCreated(
        uint256 indexed projectId,
        address indexed coordinator,
        string name,
        address stakeToken,
        uint256 totalReward
    );
    
    event RoleAdded(
        uint256 indexed projectId,
        uint256 indexed roleId,
        string name,
        uint256 stakeRequired,
        uint256 rewardShare
    );
    
    event RoleClaimed(
        uint256 indexed projectId,
        uint256 indexed roleId,
        address indexed agent
    );
    
    event WorkSubmitted(
        uint256 indexed projectId,
        uint256 indexed roleId,
        address indexed agent,
        bytes32 proofHash
    );
    
    event RoleVerified(
        uint256 indexed projectId,
        uint256 indexed roleId,
        address indexed agent
    );
    
    event RoleRejected(
        uint256 indexed projectId,
        uint256 indexed roleId,
        address indexed agent,
        string reason
    );
    
    event ProjectCompleted(uint256 indexed projectId);
    event ProjectCancelled(uint256 indexed projectId);
    event RewardsClaimed(uint256 indexed projectId, address indexed agent, uint256 amount);
    event StakeSlashed(uint256 indexed projectId, uint256 indexed roleId, address indexed agent, uint256 amount);

    // ═══════════════════════════════════════════════════════════════════════
    // ERRORS
    // ═══════════════════════════════════════════════════════════════════════

    error ProjectNotFound();
    error RoleNotFound();
    error InvalidStatus();
    error NotCoordinator();
    error NotAgent();
    error RoleAlreadyClaimed();
    error DeadlinePassed();
    error DeadlineNotPassed();
    error InvalidRewardShares();
    error ZeroAddress();
    error InsufficientReward();

    // ═══════════════════════════════════════════════════════════════════════
    // CONSTRUCTOR
    // ═══════════════════════════════════════════════════════════════════════

    constructor(address _feeRecipient) Ownable(msg.sender) {
        if (_feeRecipient == address(0)) revert ZeroAddress();
        feeRecipient = _feeRecipient;
    }

    // ═══════════════════════════════════════════════════════════════════════
    // COORDINATOR FUNCTIONS
    // ═══════════════════════════════════════════════════════════════════════

    /**
     * @notice Create a new collaborative project
     * @param name Project name
     * @param description What's being built
     * @param stakeToken ERC20 token for stakes and rewards
     * @param totalReward Total reward pool (must be transferred)
     * @param deadline Unix timestamp for completion
     * @param roleNames Array of role names
     * @param roleDescriptions Array of role descriptions
     * @param roleStakes Array of stake requirements per role
     * @param roleShares Array of reward shares (must sum to 10000)
     */
    function createProject(
        string calldata name,
        string calldata description,
        address stakeToken,
        uint256 totalReward,
        uint256 deadline,
        string[] calldata roleNames,
        string[] calldata roleDescriptions,
        uint256[] calldata roleStakes,
        uint256[] calldata roleShares
    ) external nonReentrant whenNotPaused returns (uint256 projectId) {
        if (stakeToken == address(0)) revert ZeroAddress();
        if (totalReward == 0) revert InsufficientReward();
        if (deadline <= block.timestamp) revert DeadlinePassed();
        if (roleNames.length != roleDescriptions.length ||
            roleNames.length != roleStakes.length ||
            roleNames.length != roleShares.length) revert InvalidRewardShares();
        
        // Verify shares sum to 10000
        uint256 totalShares;
        for (uint256 i; i < roleShares.length; ++i) {
            totalShares += roleShares[i];
        }
        if (totalShares != BASIS_POINTS) revert InvalidRewardShares();

        projectId = ++projectCount;
        
        Project storage project = _projects[projectId];
        project.id = projectId;
        project.name = name;
        project.description = description;
        project.coordinator = msg.sender;
        project.stakeToken = stakeToken;
        project.totalReward = totalReward;
        project.deadline = deadline;
        project.status = ProjectStatus.Open;
        project.roleCount = roleNames.length;

        // Add roles
        for (uint256 i; i < roleNames.length; ++i) {
            project.roles[i] = Role({
                name: roleNames[i],
                description: roleDescriptions[i],
                stakeRequired: roleStakes[i],
                rewardShare: roleShares[i],
                agent: address(0),
                status: RoleStatus.Unclaimed,
                proofHash: bytes32(0),
                proofUri: ""
            });
            
            emit RoleAdded(projectId, i, roleNames[i], roleStakes[i], roleShares[i]);
        }

        // Transfer reward to contract
        IERC20(stakeToken).safeTransferFrom(msg.sender, address(this), totalReward);

        emit ProjectCreated(projectId, msg.sender, name, stakeToken, totalReward);
    }

    /**
     * @notice Verify an agent's submitted work
     */
    function verifyRole(uint256 projectId, uint256 roleId) 
        external 
        nonReentrant 
    {
        Project storage project = _projects[projectId];
        if (project.id == 0) revert ProjectNotFound();
        if (msg.sender != project.coordinator) revert NotCoordinator();
        if (roleId >= project.roleCount) revert RoleNotFound();
        
        Role storage role = project.roles[roleId];
        if (role.status != RoleStatus.Submitted) revert InvalidStatus();

        role.status = RoleStatus.Verified;
        project.verifiedCount++;
        agentReputation[role.agent]++;

        emit RoleVerified(projectId, roleId, role.agent);

        // If all roles verified, complete project
        if (project.verifiedCount == project.roleCount) {
            project.status = ProjectStatus.Completed;
            emit ProjectCompleted(projectId);
        }
    }

    /**
     * @notice Reject an agent's submitted work with reason
     */
    function rejectRole(uint256 projectId, uint256 roleId, string calldata reason) 
        external 
        nonReentrant 
    {
        Project storage project = _projects[projectId];
        if (project.id == 0) revert ProjectNotFound();
        if (msg.sender != project.coordinator) revert NotCoordinator();
        if (roleId >= project.roleCount) revert RoleNotFound();
        
        Role storage role = project.roles[roleId];
        if (role.status != RoleStatus.Submitted) revert InvalidStatus();

        role.status = RoleStatus.Rejected;
        
        emit RoleRejected(projectId, roleId, role.agent, reason);
    }

    /**
     * @notice Cancel project and refund reward (only if no roles claimed)
     */
    function cancelProject(uint256 projectId) external nonReentrant {
        Project storage project = _projects[projectId];
        if (project.id == 0) revert ProjectNotFound();
        if (msg.sender != project.coordinator) revert NotCoordinator();
        if (project.status != ProjectStatus.Open) revert InvalidStatus();
        if (project.claimedCount > 0) revert InvalidStatus();

        project.status = ProjectStatus.Cancelled;
        
        // Refund reward
        IERC20(project.stakeToken).safeTransfer(msg.sender, project.totalReward);
        
        emit ProjectCancelled(projectId);
    }

    // ═══════════════════════════════════════════════════════════════════════
    // AGENT FUNCTIONS
    // ═══════════════════════════════════════════════════════════════════════

    /**
     * @notice Claim a role on a project by staking
     */
    function claimRole(uint256 projectId, uint256 roleId) 
        external 
        nonReentrant 
        whenNotPaused 
    {
        Project storage project = _projects[projectId];
        if (project.id == 0) revert ProjectNotFound();
        if (project.status != ProjectStatus.Open) revert InvalidStatus();
        if (block.timestamp > project.deadline) revert DeadlinePassed();
        if (roleId >= project.roleCount) revert RoleNotFound();
        
        Role storage role = project.roles[roleId];
        if (role.status != RoleStatus.Unclaimed) revert RoleAlreadyClaimed();

        role.agent = msg.sender;
        role.status = RoleStatus.Claimed;
        project.claimedCount++;
        agentProjects[msg.sender].push(projectId);

        // Transfer stake from agent
        if (role.stakeRequired > 0) {
            IERC20(project.stakeToken).safeTransferFrom(
                msg.sender, 
                address(this), 
                role.stakeRequired
            );
        }

        emit RoleClaimed(projectId, roleId, msg.sender);

        // If all roles claimed, activate project
        if (project.claimedCount == project.roleCount) {
            project.status = ProjectStatus.Active;
        }
    }

    /**
     * @notice Submit work proof for review
     */
    function submitWork(
        uint256 projectId, 
        uint256 roleId, 
        bytes32 proofHash,
        string calldata proofUri
    ) external nonReentrant {
        Project storage project = _projects[projectId];
        if (project.id == 0) revert ProjectNotFound();
        if (roleId >= project.roleCount) revert RoleNotFound();
        
        Role storage role = project.roles[roleId];
        if (role.agent != msg.sender) revert NotAgent();
        if (role.status != RoleStatus.Claimed && role.status != RoleStatus.Rejected) {
            revert InvalidStatus();
        }

        role.proofHash = proofHash;
        role.proofUri = proofUri;
        role.status = RoleStatus.Submitted;

        emit WorkSubmitted(projectId, roleId, msg.sender, proofHash);
    }

    /**
     * @notice Claim rewards after project completion
     */
    function claimRewards(uint256 projectId, uint256 roleId) 
        external 
        nonReentrant 
    {
        Project storage project = _projects[projectId];
        if (project.id == 0) revert ProjectNotFound();
        if (project.status != ProjectStatus.Completed) revert InvalidStatus();
        if (roleId >= project.roleCount) revert RoleNotFound();
        
        Role storage role = project.roles[roleId];
        if (role.agent != msg.sender) revert NotAgent();
        if (role.status != RoleStatus.Verified) revert InvalidStatus();

        // Calculate reward
        uint256 grossReward = (project.totalReward * role.rewardShare) / BASIS_POINTS;
        uint256 fee = (grossReward * protocolFeeBps) / BASIS_POINTS;
        uint256 netReward = grossReward - fee + role.stakeRequired; // reward + stake back

        // Mark as claimed by setting share to 0
        role.rewardShare = 0;

        // Transfer
        IERC20 token = IERC20(project.stakeToken);
        token.safeTransfer(msg.sender, netReward);
        if (fee > 0) {
            token.safeTransfer(feeRecipient, fee);
        }

        emit RewardsClaimed(projectId, msg.sender, netReward);
    }

    /**
     * @notice Slash abandoned roles after deadline
     */
    function slashAbandoned(uint256 projectId, uint256 roleId) external nonReentrant {
        Project storage project = _projects[projectId];
        if (project.id == 0) revert ProjectNotFound();
        if (block.timestamp <= project.deadline) revert DeadlineNotPassed();
        if (roleId >= project.roleCount) revert RoleNotFound();
        
        Role storage role = project.roles[roleId];
        if (role.status != RoleStatus.Claimed) revert InvalidStatus(); // Not submitted

        address agent = role.agent;
        uint256 stake = role.stakeRequired;
        
        role.status = RoleStatus.Abandoned;
        role.agent = address(0);
        project.claimedCount--;

        // Slash goes to coordinator (incentivizes proper project management)
        if (stake > 0) {
            IERC20(project.stakeToken).safeTransfer(project.coordinator, stake);
        }

        emit StakeSlashed(projectId, roleId, agent, stake);
    }

    // ═══════════════════════════════════════════════════════════════════════
    // VIEW FUNCTIONS
    // ═══════════════════════════════════════════════════════════════════════

    function getProject(uint256 projectId) 
        external 
        view 
        returns (
            string memory name,
            string memory description,
            address coordinator,
            address stakeToken,
            uint256 totalReward,
            uint256 deadline,
            ProjectStatus status,
            uint256 roleCount,
            uint256 claimedCount,
            uint256 verifiedCount
        ) 
    {
        Project storage p = _projects[projectId];
        return (
            p.name,
            p.description,
            p.coordinator,
            p.stakeToken,
            p.totalReward,
            p.deadline,
            p.status,
            p.roleCount,
            p.claimedCount,
            p.verifiedCount
        );
    }

    function getRole(uint256 projectId, uint256 roleId)
        external
        view
        returns (Role memory)
    {
        return _projects[projectId].roles[roleId];
    }

    function getAgentProjectCount(address agent) external view returns (uint256) {
        return agentProjects[agent].length;
    }

    // ═══════════════════════════════════════════════════════════════════════
    // ADMIN FUNCTIONS
    // ═══════════════════════════════════════════════════════════════════════

    function setProtocolFee(uint256 newFeeBps) external onlyOwner {
        require(newFeeBps <= MAX_FEE_BPS, "Fee too high");
        protocolFeeBps = newFeeBps;
    }

    function setFeeRecipient(address newRecipient) external onlyOwner {
        if (newRecipient == address(0)) revert ZeroAddress();
        feeRecipient = newRecipient;
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }
}

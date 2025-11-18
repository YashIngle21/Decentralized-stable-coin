// SPDX-License-Identifier: MIT

pragma solidity ^0.8.20;

/**
*
* @title DSCEngine
* author: Yash Ingle
* Price Feed: Chainlink
* The system is designed to be as minimal as possible and have the tokens maintain a 1 token == $1 peg.
* This stablecoin has properties:
* - Exogenous Collateral
* - Dollar Pegged
* - Algorithmically Stable
*
* It is similar to DAI if DAI had no governance, no special tokens,no fees and was only backed by WETH and WBTC.
*
*Our DSC system shoould always be over-collateralized At no point should the value of the collateral be less than the value of the DSC minted.
*
* @notice This contract is the core of the DSC system, It handles all the logic for minting and redeeming DSC stablecoin and depositing & withdrawing collateral.
* @notice This contract is very loosely based on the MakerDAO DSS system.
*/


import {DecentralizedStableCoin} from "./DecentralizedStableCoin.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {AggregatorV3Interface} from "@chainlink/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";


contract DSCEngine is ReentrancyGuard {

    error DSCEngine__AmountMustBeGreaterThanZero();
    error DSCEngine__TokenAddressesAndPriceFeedAddressesLengthsMustBeTheSame();
    error DSCEngine__TokenNotAllowed();
    error DSCEngine__TransferFailed();
    error DSCEngine__HealthFactorIsBroken(uint256 userHealthFactor, uint256 MIN_HEALTH_FACTOR);
    error DSCEngine__MintingFailed();


    uint256 private constant ADDITIONAL_FEED_PRECISION = 1e10;
    uint256 private constant PRECISION = 1e18;
    uint256 private constant LIQUIDATION_THRESHOLD = 50; // 200% overcollateralized menaing to borrow 100 DSC you must have $200 worth of collateral
    uint256 private constant LIQUIDATION_PRECISION = 100;
    uint256 private constant MIN_HEALTH_FACTOR = 1e18;

    mapping(address token => address priceFeed) private s_priceFeeds;  //tokenToPriceFeed
    mapping(address user => mapping(address token => uint256 amount)) private s_collateralDeposited;
    mapping(address user => uint256 amountDscMinted) private s_DSCMinted;
    address[] private s_collateralTokens;

    event CollateralDeposited(address indexed user, address indexed token, uint256 indexed amount);

    DecentralizedStableCoin private immutable i_dsc;

    modifier moreThanZero(uint256 amount){
        if(amount <=0){
            revert DSCEngine__AmountMustBeGreaterThanZero();
        }
        _;
    }

    modifier isAllowedToken(address token){
        if(s_priceFeeds[token] == address(0)){
            revert DSCEngine__TokenNotAllowed();
        }
        _;
    }




    constructor(address[] memory tokenAddresses, address[] memory priceFeedAddresses, address dscAddress){

        if(tokenAddresses.length != priceFeedAddresses.length){
            revert DSCEngine__TokenAddressesAndPriceFeedAddressesLengthsMustBeTheSame();
        }

        for(uint256 i=0 ; i< tokenAddresses.length ; i++){
            s_priceFeeds[tokenAddresses[i]] = priceFeedAddresses[i];
            s_collateralTokens.push(tokenAddresses[i]);
        }

        i_dsc = DecentralizedStableCoin(dscAddress);

    }


    function depositCollateralAndMintDSC() external {}

    /**
    * @notice Deposit collateral and mint DSC. Also follows CEI pattern
    * @param tokenCollateralAddress The address of the token collateral to deposit
    * @param amountCollateral The amount of collateral to deposit
    */

    function depositCollateral(address tokenCollateralAddress, uint256 amountCollateral) external moreThanZero(amountCollateral) isAllowedToken(tokenCollateralAddress) nonReentrant{
        
        s_collateralDeposited[msg.sender][tokenCollateralAddress] += amountCollateral;
        emit CollateralDeposited(msg.sender, tokenCollateralAddress, amountCollateral);

        IERC20(tokenCollateralAddress).transferFrom(msg.sender, address(this), amountCollateral);

        bool success = IERC20(tokenCollateralAddress).transferFrom(msg.sender, address(this), amountCollateral);
        if(!success){
            revert DSCEngine__TransferFailed();
        }
    }

    function redeemCollateralForDSC() external {}

    function redeemCollateral() external{}

    /**
    * @notice Mint DSC by depositing collateral and following CEI pattern
    * @param ammountDscToMint The amount of DSC to mint
    * @notice They must have more collateral value than  the minimum threshold
    */

    function mintDSC(uint256 ammountDscToMint) external moreThanZero(ammountDscToMint) nonReentrant{

        s_DSCMinted[msg.sender] += ammountDscToMint;
        // if they minted too much against the value of their collateral, revert
        _revertIfHealthFactorIsBroken(msg.sender);
        bool minted = i_dsc.mint(msg.sender, ammountDscToMint);
        if(!minted){
            revert DSCEngine__MintingFailed();
        }

    }   

    function burnDSC() external {}

    function liquidate() external {}

    function getHealthFactor()external view{}



    function _getAccountInformation(address user) private view returns(uint256 totalDscMinted, uint256 collateralValueInUsd) {
        totalDscMinted = s_DSCMinted[user];
        collateralValueInUsd = getAccountCollateralValue(user);
    }

    /*
    * Returns how close to liquidation a user is
    * If user goes below 1, then they can be liquidated
    */
    function _healthFactor(address user) private view returns(uint256){

        
        // For $1000 ETH collateral person mints 200 DSC
        // 1000 *50/100 = $500/200 = (2.5 > 1) so they are 200% overcollateralized and in a good state

        (uint256 totalDSCMinted, uint256 collateralValueInUsd) = _getAccountInformation(user);
        uint256 collateralAdjustedForThreshold = (collateralValueInUsd * LIQUIDATION_THRESHOLD) / LIQUIDATION_PRECISION;
        return (totalDSCMinted * PRECISION) / collateralAdjustedForThreshold;
    }


    function _revertIfHealthFactorIsBroken(address user) internal view{
        // 1. Check health factor (do they have enough collateral to cover the DSC they minted?)
        // 2. If not, revert
        uint256 userHealthFactor = _healthFactor(user);
        if(userHealthFactor < MIN_HEALTH_FACTOR){
            revert DSCEngine__HealthFactorIsBroken(userHealthFactor, MIN_HEALTH_FACTOR);
        }

        
    }



    function getAccountCollateralValue(address user) public view returns(uint256 totalCollateralValueInUsd){

        for(uint256 i=0 ; i< s_collateralTokens.length ; i++){
            address token = s_collateralTokens[i];
            uint256 amount = s_collateralDeposited[user][token];
            totalCollateralValueInUsd += getUsdValue(token, amount);
        }
        return totalCollateralValueInUsd;
    }

    function getUsdValue(address token, uint256 amount) public view returns(uint256){
        AggregatorV3Interface priceFeed = AggregatorV3Interface(s_priceFeeds[token]);
        (, int256 price, , , ) = priceFeed.latestRoundData();
        // 1ETH = $1000
        // The returned value from CL will be 1000 * 1e8

        return ((uint256(price) * ADDITIONAL_FEED_PRECISION) * amount) / PRECISION;
    }
}
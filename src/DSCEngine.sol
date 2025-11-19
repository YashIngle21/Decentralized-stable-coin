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
    error DSCEngine__HealthFactorOk();
    error DSCEngine__HealthFactorNotImproved();


    uint256 private constant ADDITIONAL_FEED_PRECISION = 1e10;
    uint256 private constant PRECISION = 1e18;
    uint256 private constant LIQUIDATION_THRESHOLD = 50; // 200% overcollateralized menaing to borrow 100 DSC you must have $200 worth of collateral
    uint256 private constant LIQUIDATION_PRECISION = 100;
    uint256 private constant MIN_HEALTH_FACTOR = 1e18;
    uint256 private constant LIQUIDATION_BONUS = 10;

    mapping(address token => address priceFeed) private s_priceFeeds;  //tokenToPriceFeed
    mapping(address user => mapping(address token => uint256 amount)) private s_collateralDeposited;
    mapping(address user => uint256 amountDscMinted) private s_DSCMinted;
    address[] private s_collateralTokens;

    event CollateralDeposited(address indexed user, address indexed token, uint256 indexed amount);
    event CollateralRedeemed(address indexed redeemedFrom, address indexed redeemedTo, uint256  amount, address indexed token);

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

    /*
     * @param tokenCollateralAddress: The ERC20 token address of the collateral you're depositing
     * @param amountCollateral: The amount of collateral you're depositing
     * @param amountDscToMint: The amount of DSC you want to mint
     * @notice This function will deposit your collateral and mint DSC in one transaction
     */

    function depositCollateralAndMintDSC(
        address tokenCollateralAddress, 
        uint256 amountCollateral, 
        uint256 amountDscToMint
    ) external {
        depositCollateral(tokenCollateralAddress,amountCollateral);
        mintDSC(amountDscToMint);
    }

    /**
    * @notice Deposit collateral and mint DSC. Also follows CEI pattern
    * @param tokenCollateralAddress The address of the token collateral to deposit
    * @param amountCollateral The amount of collateral to deposit
    */

    function depositCollateral(address tokenCollateralAddress, uint256 amountCollateral) public moreThanZero(amountCollateral) isAllowedToken(tokenCollateralAddress) nonReentrant{
        
        s_collateralDeposited[msg.sender][tokenCollateralAddress] += amountCollateral;
        emit CollateralDeposited(msg.sender, tokenCollateralAddress, amountCollateral);

        IERC20(tokenCollateralAddress).transferFrom(msg.sender, address(this), amountCollateral);

        bool success = IERC20(tokenCollateralAddress).transferFrom(msg.sender, address(this), amountCollateral);
        if(!success){
            revert DSCEngine__TransferFailed();
        }
    }

    /*
     * @param tokenCollateralAddress: The ERC20 token address of the collateral you're withdrawing
     * @param amountCollateral: The amount of collateral you're withdrawing
     * @param amountDscToBurn: The amount of DSC you want to burn
     * @notice This function will withdraw your collateral and burn DSC in one transaction
     */
    function redeemCollateralForDSC(address tokenCollateralAddress, uint256 amountCollateral, uint256 amountDscToBurn) external {

        burnDSC(amountDscToBurn);
        redeemCollateral(tokenCollateralAddress , amountCollateral);
    }

    // CEI : Checks, Effects, Interactions
    function redeemCollateral(address tokenCollateralAddress, uint256 amountCollateral) public moreThanZero(amountCollateral) nonReentrant{
        
        _redeemCollateral(tokenCollateralAddress, amountCollateral, msg.sender,msg.sender);
        _revertIfHealthFactorIsBroken(msg.sender);

    }

    /**
    * @notice Mint DSC by depositing collateral and following CEI pattern
    * @param ammountDscToMint The amount of DSC to mint
    * @notice They must have more collateral value than  the minimum threshold
    */

    function mintDSC(uint256 ammountDscToMint) public moreThanZero(ammountDscToMint) nonReentrant{

        s_DSCMinted[msg.sender] += ammountDscToMint;
        // if they minted too much against the value of their collateral, revert
        _revertIfHealthFactorIsBroken(msg.sender);
        bool minted = i_dsc.mint(msg.sender, ammountDscToMint);
        if(!minted){
            revert DSCEngine__MintingFailed();
        }

    }   

    function burnDSC(uint256 amount) public moreThanZero(amount) {

        _burnDSC(amount,msg.sender,msg.sender);
        _revertIfHealthFactorIsBroken(msg.sender); // I dont think this would ever hit...
    }


    // If we do start nearing undercollaterization, we need someone to to liquidate positions

    // $100 ETH backing $50 DSC
    // And then if $20 ETH back $50 DSC <- DSC isnt worth $1 now
    
    // If $75 ETh bakcing $50 DSC which is way lower than the minimum collateral threshold
    //  Liquidator takes off $75 backing and burns off the $50 DSC

    // If someone is alomost undercollateralized, we will pay you to liquidate them!!

    /*
     * @param collateral: The ERC20 token address of the collateral you're using to make the protocol solvent again.
     * This is collateral that you're going to take from the user who is insolvent.
     * In return, you have to burn your DSC to pay off their debt, but you don't pay off your own.
     * @param user: The user who is insolvent. They have to have a _healthFactor below MIN_HEALTH_FACTOR
     * @param debtToCover: The amount of DSC you want to burn to cover the user's debt.
     *
     * @notice: You can partially liquidate a user.
     * @notice: You will get a 10% LIQUIDATION_BONUS for taking the users funds.
    * @notice: This function working assumes that the protocol will be roughly 150% overcollateralized in order for this
    to work.
    * @notice: A known bug would be if the protocol was only 100% collateralized, we wouldn't be able to liquidate
    anyone.
     * For example, if the price of the collateral plummeted before anyone could be liquidated.
     */
    function liquidate(address collateral, address user, uint256 debtToCover) external moreThanZero(debtToCover) nonReentrant{

        // need to chk health factor of the user
        uint256 startingHealthFactor = _healthFactor(user);
        if(startingHealthFactor >= MIN_HEALTH_FACTOR){
            revert DSCEngine__HealthFactorOk();
        }

        //We want to burn their DSC "debt"
        // And take their collateral
        // Bad user : $140 ETH, $100 DSC
        // debtToCover = $100
        // $100 of DSC = ??? ETH
        // Suppose its equal to 0.05 ETH
        // We also give them a 10% bonus
        // So we are giving the liquidator $110 WETH fir $100 DSC
        // We should implement a feature to liquidate in the event the protocol is insolvent
        // And sweep extra amounts into a treasury
        
        // 0.05 *10/100 = 0.005 ETH bonus
        // Getting 0.05 + 0.005 = 0.055 ETH
        uint256 tokenAmountFromDebtCovered = getTokenAmountFromUsd(collateral, debtToCover);
        uint256 bonusCollateral = (tokenAmountFromDebtCovered * LIQUIDATION_BONUS) / LIQUIDATION_PRECISION;
        uint256 totalCollateralToRedeem = tokenAmountFromDebtCovered + bonusCollateral;
        _redeemCollateral(collateral, totalCollateralToRedeem, user, msg.sender);
        //burn the DSC
        _burnDSC(debtToCover, user,msg.sender);

        uint256 endingUserHealthFactor = _healthFactor(user);
        if(endingUserHealthFactor <= startingHealthFactor){
            revert DSCEngine__HealthFactorNotImproved();
        }

        _revertIfHealthFactorIsBroken(msg.sender);

    }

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

    function _burnDSC(uint256 amountDscToBurn, address OnBehalfOf, address dscFrom) private{
        s_DSCMinted[OnBehalfOf] -= amountDscToBurn;
        bool success = i_dsc.transferFrom(dscFrom,address(this),amountDscToBurn);
        // This conditioal is hypothetoically unreachable
        if(!success){
            revert DSCEngine__TransferFailed();
        }
        i_dsc.burn(amountDscToBurn);
    }

    function _redeemCollateral(address tokenCollateralAddress, uint256 amountCollateral, address from, address to) private {
        s_collateralDeposited[from][tokenCollateralAddress] -= amountCollateral;
        emit CollateralRedeemed(from, to, amountCollateral, tokenCollateralAddress);

        bool success = IERC20(tokenCollateralAddress).transfer(to,amountCollateral);
        if(!success){
            revert DSCEngine__TransferFailed();
        }
    }

    function getTokenAmountFromUsd(address token, uint256 usdAmountInWei) public view returns(uint256){
        // price of ETH(token)
        // $/ETH
        // IF $2000/ ETH then for $1000 = 0.5 ETH
        AggregatorV3Interface priceFeed = AggregatorV3Interface(s_priceFeeds[token]);
        (,int256 price,,,) = priceFeed.latestRoundData();
        return (usdAmountInWei * PRECISION) / (uint256(price)  * ADDITIONAL_FEED_PRECISION);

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

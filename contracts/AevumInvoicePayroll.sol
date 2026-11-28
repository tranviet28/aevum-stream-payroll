// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title AevumInvoicePayroll
/// @notice Hardened tUSD8 invoice settlement, Confirmation-of-Payee, and linear streaming payroll for QDAY Aevum Testnet (Chain ID 44005).
contract AevumInvoicePayroll {
    struct Invoice {
        address payer;
        address payee;
        uint256 amount;
        bytes32 memoHash;
        uint64 dueAt;
        bool payeeConfirmed;
        bool paid;
        bool cancelled;
    }

    struct Stream {
        address payer;
        address payee;
        uint256 totalAmount;
        uint256 claimed;
        uint64 startAt;
        uint64 endAt;
        bool cancelled;
    }

    event InvoiceCreated(uint256 indexed invoiceId, address indexed payer, address indexed payee, uint256 amount);
    event PayeeConfirmed(uint256 indexed invoiceId, address indexed payee);
    event InvoiceCancelled(uint256 indexed invoiceId, address indexed payer);
    event InvoiceSettled(uint256 indexed invoiceId, address indexed payee, uint256 amount);
    event StreamCreated(uint256 indexed streamId, address indexed payer, address indexed payee, uint256 totalAmount, uint64 endAt);
    event StreamClaimed(uint256 indexed streamId, address indexed payee, uint256 amount);
    event StreamCancelled(uint256 indexed streamId, uint256 payeePayout, uint256 payerRefund);

    address public immutable token; // tUSD8 on Aevum Testnet
    uint256 public nextInvoiceId = 1;
    uint256 public nextStreamId = 1;
    uint256 private locked = 1;

    mapping(uint256 => Invoice) public invoices;
    mapping(uint256 => Stream) public streams;

    modifier nonReentrant() {
        require(locked == 1, "reentrancy");
        locked = 2;
        _;
        locked = 1;
    }

    constructor(address _tUsd8) {
        require(_tUsd8 != address(0), "zero token");
        token = _tUsd8;
    }

    function _safeTransfer(address to, uint256 amount) internal {
        (bool ok, bytes memory data) = token.call(abi.encodeWithSignature("transfer(address,uint256)", to, amount));
        require(ok && (data.length == 0 || abi.decode(data, (bool))), "safeTransfer failed");
    }

    function _safeTransferFrom(address from, address to, uint256 amount) internal {
        (bool ok, bytes memory data) = token.call(abi.encodeWithSignature("transferFrom(address,address,uint256)", from, to, amount));
        require(ok && (data.length == 0 || abi.decode(data, (bool))), "safeTransferFrom failed");
    }

    function createInvoice(address payee, uint256 amount, bytes32 memoHash, uint64 dueAt) external returns (uint256 id) {
        require(payee != address(0) && payee != msg.sender, "invalid payee");
        require(amount > 0, "zero amount");
        require(dueAt == 0 || dueAt > block.timestamp, "dueAt in past");
        id = nextInvoiceId++;
        invoices[id] = Invoice({
            payer: msg.sender,
            payee: payee,
            amount: amount,
            memoHash: memoHash,
            dueAt: dueAt,
            payeeConfirmed: false,
            paid: false,
            cancelled: false
        });
        emit InvoiceCreated(id, msg.sender, payee, amount);
    }

    function confirmPayee(uint256 invoiceId) external {
        Invoice storage inv = invoices[invoiceId];
        require(msg.sender == inv.payee, "only payee");
        require(!inv.paid && !inv.cancelled, "closed invoice");
        inv.payeeConfirmed = true;
        emit PayeeConfirmed(invoiceId, msg.sender);
    }

    function cancelInvoice(uint256 invoiceId) external {
        Invoice storage inv = invoices[invoiceId];
        require(msg.sender == inv.payer, "only payer");
        require(!inv.paid && !inv.cancelled, "closed invoice");
        inv.cancelled = true;
        emit InvoiceCancelled(invoiceId, msg.sender);
    }

    function settleInvoice(uint256 invoiceId) external nonReentrant {
        Invoice storage inv = invoices[invoiceId];
        require(msg.sender == inv.payer, "only payer");
        require(!inv.cancelled && !inv.paid, "closed invoice");
        require(inv.payeeConfirmed, "payee not confirmed");
        require(inv.dueAt == 0 || block.timestamp <= inv.dueAt, "invoice expired");
        inv.paid = true;
        _safeTransferFrom(msg.sender, inv.payee, inv.amount);
        emit InvoiceSettled(invoiceId, inv.payee, inv.amount);
    }

    function createStream(address payee, uint256 totalAmount, uint64 durationSec) external nonReentrant returns (uint256 id) {
        require(payee != address(0) && payee != msg.sender, "invalid payee");
        require(totalAmount > 0 && durationSec > 0, "invalid stream");
        _safeTransferFrom(msg.sender, address(this), totalAmount);
        id = nextStreamId++;
        uint64 start = uint64(block.timestamp);
        uint64 end = start + durationSec;
        streams[id] = Stream({
            payer: msg.sender,
            payee: payee,
            totalAmount: totalAmount,
            claimed: 0,
            startAt: start,
            endAt: end,
            cancelled: false
        });
        emit StreamCreated(id, msg.sender, payee, totalAmount, end);
    }

    function vestedAmount(uint256 streamId) public view returns (uint256) {
        Stream memory s = streams[streamId];
        if (s.totalAmount == 0 || s.cancelled) return s.claimed;
        if (block.timestamp <= s.startAt) return 0;
        if (block.timestamp >= s.endAt) return s.totalAmount;
        uint256 elapsed = block.timestamp - s.startAt;
        uint256 dur = s.endAt - s.startAt;
        return (s.totalAmount * elapsed) / dur;
    }

    function claimStream(uint256 streamId) external nonReentrant returns (uint256 payout) {
        Stream storage s = streams[streamId];
        require(msg.sender == s.payee, "only payee");
        require(!s.cancelled, "stream cancelled");
        uint256 vested = vestedAmount(streamId);
        payout = vested - s.claimed;
        require(payout > 0, "nothing to claim");
        s.claimed += payout;
        _safeTransfer(s.payee, payout);
        emit StreamClaimed(streamId, s.payee, payout);
    }

    function cancelStream(uint256 streamId) external nonReentrant {
        Stream storage s = streams[streamId];
        require(msg.sender == s.payer, "only payer");
        require(!s.cancelled, "already cancelled");
        uint256 vested = vestedAmount(streamId);
        uint256 payeePayout = vested - s.claimed;
        uint256 payerRefund = s.totalAmount - vested;
        s.cancelled = true;
        s.claimed = vested;
        if (payeePayout > 0) _safeTransfer(s.payee, payeePayout);
        if (payerRefund > 0) _safeTransfer(s.payer, payerRefund);
        emit StreamCancelled(streamId, payeePayout, payerRefund);
    }
}

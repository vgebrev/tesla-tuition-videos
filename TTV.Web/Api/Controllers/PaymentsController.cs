using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Net.Http.Headers;
using TTV.Application.Managers;
using TTV.Domain.Entities;
using TTV.Web.Api.MappingExtensions;
using TTV.Web.Shared;

namespace TTV.Web.Api.Controllers;
[Route("payments")]
[ApiController]
public class PaymentsController(ILogger<PaymentsController> logger, IPaymentManager paymentManager) : ControllerBase
{
    private readonly ILogger<PaymentsController> logger = logger;
    private readonly IPaymentManager paymentManager = paymentManager;

    [HttpPost]
    [Authorize]
    public async Task<ActionResult<ResultDto<PaymentDto?>>> InitiateOrderPayment([FromBody] PaymentInitiateDto initiatePaymentDto, CancellationToken cancellationToken = default)
    {
        logger.LogInformation("{MethodName} order {OrderId} via {PaymentMethod}",
            nameof(InitiateOrderPayment), initiatePaymentDto.OrderId, initiatePaymentDto.PaymentMethod);
        var result = await paymentManager.InitiateOrderPaymentAsync(initiatePaymentDto.OrderId, (PaymentType)(int)initiatePaymentDto.PaymentMethod, cancellationToken);
        var response = new ResultDto<PaymentDto?>(result.Value.ToPaymentDto(), result.IsSuccess, result.Message);
        if (!response.IsSuccess)
        {
            return UnprocessableEntity(response);
        }
        return Ok(response);
    }

    [HttpPost("confirm-payfast")]
    [AllowAnonymous]
    public async Task<ActionResult> ConfirmPaymentPayfast([FromForm] Dictionary<string, string> confirmationData, CancellationToken cancellationToken = default)
    {
        // Named fields, not {@Data}. The full ITN payload carries the buyer's email address and
        // name alongside the signature, and this line runs on every notification — so destructuring
        // it wrote customer PII into the log on each payment. The identifiers below are what any
        // reconciliation actually needs; the complete payload is already persisted against the
        // payment record in PayfastPaymentConfirmation.Payload if it is ever wanted.
        logger.LogInformation("{MethodName} payment {PaymentId} pf_payment_id {PayfastPaymentId} status {PaymentStatus} gross {AmountGross}",
            nameof(ConfirmPaymentPayfast),
            confirmationData.GetValueOrDefault("m_payment_id"),
            confirmationData.GetValueOrDefault("pf_payment_id"),
            confirmationData.GetValueOrDefault("payment_status"),
            confirmationData.GetValueOrDefault("amount_gross"));
        try
        {
            var paymentId = Guid.Parse(confirmationData["m_payment_id"]);
            confirmationData.Add("pf_host", new Uri(Request.Headers[HeaderNames.Referer].ToString()).Host);
            await paymentManager.ConfirmPaymentAsync(paymentId, PaymentType.Payfast, confirmationData, cancellationToken);
        }
        catch (Exception ex)
        {
            // The only source of errors at this point is a malicious actor or a bug on our side.
            // Nothing Payfast can do in either case, so we log the error and return Ok() to stop Payfast from retrying the request.
            logger.LogError(ex, "Could not confirm Payfast payment");
        }
        return Ok();
    }
}

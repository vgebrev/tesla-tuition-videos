using Shouldly;
using TTV.Infrastructure;

namespace TTV.Tests;

/// <remarks>
/// The payload below is synthetic. An earlier version of this test used a captured live ITN
/// together with the real merchant passphrase — which meant a passing test was proof the
/// passphrase was genuine. Payfast's signature is an MD5 over the field ordering and escaping,
/// so any consistent payload exercises the algorithm equally well; there is no reason to use a
/// real one. Keep it that way.
/// </remarks>
public class PayfastSignatureTests
{
    private const string Payload =
        "m_payment_id=00000000-0000-0000-0000-000000000001&pf_payment_id=1234567" +
        "&payment_status=COMPLETE&item_name=Order%231&item_description=" +
        "&amount_gross=80.00&amount_fee=-2.30&amount_net=77.70" +
        "&custom_str1=&custom_str2=&custom_str3=&custom_str4=&custom_str5=" +
        "&custom_int1=&custom_int2=&custom_int3=&custom_int4=&custom_int5=" +
        "&name_first=&name_last=&email_address=buyer%40example.com&merchant_id=10000100" +
        "&signature=46e91e21771137b619317c91738bbda6";

    private const string Passphrase = "test-passphrase";

    [Fact]
    public void TestSignature()
    {
        var data = ParsePayload();

        var signature = GenerateSignature(SignedFields(data), Passphrase);

        signature.ShouldBe(data["signature"]);
    }

    [Fact]
    public void SignatureDependsOnThePassphrase()
    {
        var data = ParsePayload();

        var withWrongPassphrase = GenerateSignature(SignedFields(data), "not-the-passphrase");

        withWrongPassphrase.ShouldNotBe(data["signature"]);
    }

    private static Dictionary<string, string> ParsePayload() =>
        Payload.Split("&")
            .Select(x => x.Split("="))
            .ToDictionary(x => x[0], x => Uri.UnescapeDataString(x[1]));

    /// <summary>The fields Payfast signs — everything except the signature itself and pf_host.</summary>
    private static Dictionary<string, string> SignedFields(Dictionary<string, string> data) =>
        data.Where(kvp => kvp.Key != "signature" && kvp.Key != "pf_host")
            .ToDictionary(kvp => kvp.Key, kvp => kvp.Value ?? string.Empty);

    private static string DataToString(Dictionary<string, string> data, bool urlEncode = true)
    {
        return string.Join("&", data.Keys.Select(k => $"{k}={(urlEncode ? Uri.EscapeDataString(data[k]) : data[k])}"));
    }

    private static string GenerateSignature(Dictionary<string, string> data, string? passphrase = null, bool urlEncode = true)
    {
        var signature = DataToString(data, urlEncode);
        if (!string.IsNullOrEmpty(passphrase))
            signature += $"&passphrase={passphrase}";
        return signature.ToMD5Hash();
    }
}

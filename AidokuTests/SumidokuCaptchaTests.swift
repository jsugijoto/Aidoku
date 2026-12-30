//
//  SumidokuCaptchaTests.swift
//  Aidoku
//

import Foundation
import Testing
@testable import Aidoku

@Suite struct SumidokuCaptchaTests {
    @Test func detectsComixWafMessage() {
        #expect(SumidokuCaptcha.isCaptchaMessage(
            "Response returned WAF challenge page instead of JSON data. "
                + "Please open Comix Settings and Verify Captcha to resolve this issue."
        ))
    }

    @Test func detectsCaptchaVariants() {
        #expect(SumidokuCaptcha.isCaptchaMessage("captcha_required"))
        #expect(SumidokuCaptcha.isCaptchaMessage("Cloudflare challenge, just a moment"))
        #expect(SumidokuCaptcha.isCaptchaMessage("Please verify you are human"))
        #expect(SumidokuCaptcha.isCaptchaMessage("Verification required"))
        #expect(SumidokuCaptcha.isCaptchaMessage("waf_pass expired"))
    }

    @Test func ignoresOrdinaryErrors() {
        #expect(!SumidokuCaptcha.isCaptchaMessage("Chapter not found"))
        #expect(!SumidokuCaptcha.isCaptchaMessage("Please verify your email address"))
        #expect(!SumidokuCaptcha.isCaptchaMessage("NOT_LOGGED_IN"))
        #expect(!SumidokuCaptcha.isCaptchaMessage("SERVER_ERROR_500"))
        // waf as a substring of another word doesn't count
        #expect(!SumidokuCaptcha.isCaptchaMessage("swafford unavailable"))
    }

    @Test func preservesServerMessage() {
        let body = Data(#"{"message":"Response returned WAF challenge page","key":"captcha_required"}"#.utf8)
        #expect(SumidokuCaptcha.serverErrorMessage(statusCode: 502, body: body)
            == "Response returned WAF challenge page")
        let nested = Data(#"{"error":{"message":"boom","code":"source_error"}}"#.utf8)
        #expect(SumidokuCaptcha.serverErrorMessage(statusCode: 500, body: nested) == "boom")
        let plain = Data(#"{"error":"source timed out"}"#.utf8)
        #expect(SumidokuCaptcha.serverErrorMessage(statusCode: 504, body: plain)
            == "source timed out")
    }

    @Test func captchaCodeSurvivesGenericMessage() {
        let body = Data(#"{"message":"request failed","key":"captcha_required"}"#.utf8)
        let message = SumidokuCaptcha.serverErrorMessage(statusCode: 403, body: body)
        #expect(SumidokuCaptcha.isCaptchaMessage(message))
        let codeOnly = Data(#"{"key":"captcha_required"}"#.utf8)
        #expect(SumidokuCaptcha.isCaptchaMessage(
            SumidokuCaptcha.serverErrorMessage(statusCode: 403, body: codeOnly)
        ))
    }

    @Test func keepsLegacyStringsWithoutUsefulBody() {
        #expect(SumidokuCaptcha.serverErrorMessage(statusCode: 401, body: Data())
            == "NOT_LOGGED_IN")
        #expect(SumidokuCaptcha.serverErrorMessage(
            statusCode: 403,
            body: Data(#"{"error":"unauthorized"}"#.utf8)
        ) == "NOT_LOGGED_IN")
        #expect(SumidokuCaptcha.serverErrorMessage(statusCode: 500, body: Data())
            == "SERVER_ERROR_500")
        #expect(SumidokuCaptcha.serverErrorMessage(
            statusCode: 502,
            body: Data("<html><body>bad gateway</body></html>".utf8)
        ) == "SERVER_ERROR_502")
    }

    @Test func plainTextAndHtmlChallengeBodies() {
        #expect(SumidokuCaptcha.serverErrorMessage(
            statusCode: 500,
            body: Data("helper exploded".utf8)
        ) == "helper exploded")
        let html = Data("<html><title>Just a moment...</title>cloudflare</html>".utf8)
        let message = SumidokuCaptcha.serverErrorMessage(statusCode: 403, body: html)
        #expect(SumidokuCaptcha.isCaptchaMessage(message))
        #expect(!message.contains("<html>"))
    }

    @Test func streamErrorComposition() {
        #expect(SumidokuCaptcha.streamErrorMessage(code: nil, message: "boom") == "boom")
        #expect(SumidokuCaptcha.isCaptchaMessage(
            SumidokuCaptcha.streamErrorMessage(code: "captcha_required", message: "failed")
        ))
        #expect(SumidokuCaptcha.streamErrorMessage(code: nil, message: nil) == "SERVER_ERROR")
    }

    @Test func findsNestedWebLoginPreferringVerify() throws {
        // shape mirrors the live comix settings doc: the verify
        // login nests inside a group next to other items
        let json = """
        {"settings":[
          {"key":"login","title":"Log in","type":"login","value":{"Login":{
            "method":"web","url":"https://example.com/login","logout_title":null,
            "local_storage_keys":null}}},
          {"key":"__group_3","title":null,"type":"group","value":{"Group":{"items":[
            {"key":"verify","title":"Verify Comix Captcha","type":"login","value":{"Login":{
              "method":"web","url":"https://comix.ws/@waf/challenge?return=/",
              "logout_title":"Re-Verify Comix Captcha","local_storage_keys":null}}}
          ]}}}
        ],"values":{}}
        """
        let doc = try JSONDecoder().decode(
            SumidokuSourceSettingsDoc.self,
            from: Data(json.utf8)
        )
        let item = SumidokuCaptcha.webLoginItem(from: doc)
        #expect(item?.key == "verify")
        #expect(item?.title == "Verify Comix Captcha")
        #expect(item?.url.absoluteString == "https://comix.ws/@waf/challenge?return=/")
        #expect(item?.logoutTitle == "Re-Verify Comix Captcha")
    }

    @Test func skipsNonWebLogins() throws {
        let json = """
        {"settings":[
          {"key":"login","title":"Log in","type":"login","value":{"Login":{
            "method":"oauth","url":"https://example.com/oauth"}}}
        ],"values":{}}
        """
        let doc = try JSONDecoder().decode(
            SumidokuSourceSettingsDoc.self,
            from: Data(json.utf8)
        )
        #expect(SumidokuCaptcha.webLoginItem(from: doc) == nil)
    }

    @Test func cooldownWindow() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(!SumidokuCaptchaPrompt.isCoolingDown(until: nil, now: now))
        #expect(SumidokuCaptchaPrompt.isCoolingDown(
            until: now.addingTimeInterval(60), now: now
        ))
        #expect(!SumidokuCaptchaPrompt.isCoolingDown(
            until: now.addingTimeInterval(-60), now: now
        ))
    }
}

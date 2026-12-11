<#-- Rewritten from base/login/error.ftl (Keycloak 26.6.2): plain-language text first, Keycloak's reason as detail, one clear way out. -->
<#import "template.ftl" as layout>
<@layout.registrationLayout displayMessage=false; section>
    <#if section = "header">
        ${msg("kqErrorTitle")}
    <#elseif section = "form">
        <div id="kc-error-message" class="kq-error-page">
            <p>${msg("kqErrorText")}</p>
            <p class="kq-hint">${kcSanitize(message.summary)?no_esc}</p>
            <#if traceId??>
                <p class="kq-hint" id="traceId">${msg("traceIdSupportMessage", traceId)}</p>
            </#if>
            <#if !skipLink??>
                <#if client?? && client.baseUrl?has_content>
                    <a id="backToApplication" class="kq-btn kq-btn--primary" href="${client.baseUrl}">${msg("kqRestartLogin")}</a>
                <#else>
                    <#-- e.g. the dex client has no base URL: going back returns to Dex / the app, which restarts the login -->
                    <button type="button" class="kq-btn kq-btn--primary" onclick="history.back()">${msg("kqGoBack")}</button>
                </#if>
            </#if>
        </div>
    </#if>
</@layout.registrationLayout>

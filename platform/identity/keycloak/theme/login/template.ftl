<#-- Layout of every login page. Derived from base/login/template.ftl (Keycloak 26.6.2): -->
<#-- keep its <head> scripts and the nested sections (header, show-username, form, socialProviders, info). -->
<#import "footer.ftl" as loginFooter>
<#macro registrationLayout bodyClass="" displayInfo=false displayMessage=true displayRequiredFields=false>
<#-- After "forgot password", Keycloak shows the login page with this success message: we render a dedicated screen instead. -->
<#assign kqEmailSent = pageId == "login" && message?has_content && message.type == "success" && message.summary == msg("emailSentMessage")>
<#-- Tab title from the page's own heading, tags stripped (it is already escaped markup). -->
<#assign kqHeader><#nested "header"></#assign>
<#assign kqPageTitle = kqEmailSent?then(msg("kqEmailSentTitle"), kqHeader?markup_string?replace('<[^>]+>', '', 'r')?trim)>
<!DOCTYPE html>
<html lang="${lang}"<#if realm.internationalizationEnabled> dir="${(locale.rtl)?then('rtl','ltr')}"</#if>>

<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta name="color-scheme" content="light dark">
    <meta name="robots" content="noindex, nofollow">
    <title><#if kqPageTitle?has_content>${kqPageTitle?no_esc} · ${msg("kqAppName")}<#else>${title!}</#if></title>
    <link rel="icon" type="image/svg+xml" href="${url.resourcesPath}/img/favicon.svg" />
    <script>
        // Light/dark before first paint: stored choice, else the OS setting. The toggle lives in js/kubequest2.js.
        try { document.documentElement.dataset.theme = localStorage.getItem("kq-theme") || (matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light"); } catch (e) {}
    </script>
    <link rel="preload" href="${url.resourcesPath}/fonts/inter-latin.woff2" as="font" type="font/woff2" crossorigin />
    <#if properties.styles?has_content>
        <#list properties.styles?split(' ') as style>
            <link href="${url.resourcesPath}/${style}" rel="stylesheet" />
        </#list>
    </#if>
    <#if properties.scripts?has_content>
        <#list properties.scripts?split(' ') as script>
            <script src="${url.resourcesPath}/${script}" type="text/javascript"></script>
        </#list>
    </#if>
    <script type="importmap">
        {
            "imports": {
                "rfc4648": "${url.resourcesCommonPath}/vendor/rfc4648/rfc4648.js"
            }
        }
    </script>
    <script src="${url.resourcesPath}/js/menu-button-links.js" type="module"></script>
    <#if scripts??>
        <#list scripts as script>
            <script src="${script}" type="text/javascript"></script>
        </#list>
    </#if>
    <script type="module">
        <#outputformat "JavaScript">
        import { startSessionPolling } from ${(url.resourcesPath + "/js/authChecker.js")?c};

        startSessionPolling(
            ${url.ssoLoginInOtherTabsUrl?c}
        );
        </#outputformat>
    </script>
    <script type="module">
        document.addEventListener("click", (event) => {
            const link = event.target.closest("a[data-once-link]");

            if (!link) {
                return;
            }

            if (link.getAttribute("aria-disabled") === "true") {
                event.preventDefault();
                return;
            }

            const { disabledClass } = link.dataset;

            if (disabledClass) {
                link.classList.add(...disabledClass.trim().split(/\s+/));
            }

            link.setAttribute("role", "link");
            link.setAttribute("aria-disabled", "true");
        });
    </script>
    <#if authenticationSession??>
        <script type="module">
            <#outputformat "JavaScript">
            import { checkAuthSession } from ${(url.resourcesPath + "/js/authChecker.js")?c};

            checkAuthSession(
                ${authenticationSession.authSessionIdHash?c}
            );
            </#outputformat>
        </script>
    </#if>
</head>

<body class="kq ${bodyClass}" data-page-id="login-${pageId}">
<div class="kq-layout">
    <aside class="kq-brand">
        <div class="kq-brand__logo" id="kc-header-wrapper">${kcSanitize(msg("loginTitleHtml",(realm.displayNameHtml!'')))?no_esc}</div>
        <div class="kq-brand__pitch">
            <p class="kq-brand__title">${msg("kqPitchTitle")}</p>
            <p>${msg("kqPitchText")}</p>
            <ul class="kq-brand__apps">
                <li>Argo CD</li>
                <li>Grafana</li>
                <li>Headlamp</li>
                <li>kubectl</li>
            </ul>
        </div>
        <p class="kq-brand__school">
            <img src="${url.resourcesPath}/img/epitech.svg" alt="Epitech" width="72" height="18">
            <span>${msg("kqSchool")}</span>
        </p>
    </aside>

    <main class="kq-main">
        <button type="button" class="kq-theme-toggle" data-kq-theme-toggle
                data-label-dark="${msg("kqThemeDark")}" data-label-light="${msg("kqThemeLight")}" aria-label="${msg("kqThemeDark")}"></button>
        <div class="kq-card">
            <#if kqEmailSent>
            <header class="kq-card__header">
                <div class="kq-sent__icon" aria-hidden="true"></div>
                <h1 id="kc-page-title">${msg("kqEmailSentTitle")}</h1>
            </header>
            <div class="kq-sent" role="status">
                <p>${msg("kqEmailSentText")}</p>
                <p class="kq-hint">${msg("kqEmailSentHint")}</p>
                <a class="kq-btn kq-btn--secondary" href="${url.loginResetCredentialsUrl}">${msg("kqEmailResend")}</a>
                <p class="kq-sent__back"><a href="${url.loginUrl}">${msg("backToLogin")}</a></p>
            </div>
            <#else>
            <header class="kq-card__header">
                <#if !(auth?has_content && auth.showUsername() && !auth.showResetCredentials())>
                    <h1 id="kc-page-title"><#nested "header"></h1>
                <#else>
                    <#nested "show-username">
                    <div id="kc-username" class="kq-username">
                        <span id="kc-attempted-username">${auth.attemptedUsername}</span>
                        <a id="reset-login" href="${url.loginRestartFlowUrl}">${msg("restartLoginTooltip")}</a>
                    </div>
                </#if>
                <#if displayRequiredFields>
                    <p class="kq-required"><span class="required">*</span> ${msg("kqRequired")}</p>
                </#if>
            </header>

            <#-- App-initiated actions should not see warning messages about the need to complete the action during login. -->
            <#if displayMessage && message?has_content && (message.type != 'warning' || !isAppInitiatedAction??)>
                <div class="kq-alert kq-alert--${message.type}" role="<#if message.type = 'error'>alert<#else>status</#if>">
                    ${kcSanitize(message.summary)?no_esc}
                </div>
            </#if>

            <#nested "form">

            <#if auth?has_content && auth.showTryAnotherWayLink()>
                <form id="kc-select-try-another-way-form" action="${url.loginAction}" method="post">
                    <div class="kq-field">
                        <input type="hidden" name="tryAnotherWay" value="on"/>
                        <a href="#" id="try-another-way"
                           onclick="document.forms['kc-select-try-another-way-form'].requestSubmit();return false;">${msg("doTryAnotherWay")}</a>
                    </div>
                </form>
            </#if>

            <#nested "socialProviders">

            <#if displayInfo>
                <div id="kc-info" class="kq-info">
                    <#nested "info">
                </div>
            </#if>

            </#if>

            <@loginFooter.content/>
        </div>
    </main>
</div>
<#if passwordPolicies??>
<#-- Live checklist under the new-password field (js/kubequest2.js); the server still enforces the policy. -->
<template id="kq-password-rules">
    <div class="kq-rules" id="kq-rules" data-met="${msg("kqPwMet")}" data-unmet="${msg("kqPwUnmet")}">
        <p>${msg("kqPwTitle")}</p>
        <ul>
            <#if (passwordPolicies.length!-1) gt 0><li data-rule="length" data-min="${passwordPolicies.length?c}">${msg("kqPwLength", passwordPolicies.length?c)}</li></#if>
            <#if (passwordPolicies.upperCase!-1) gt 0><li data-rule="upperCase" data-min="${passwordPolicies.upperCase?c}">${msg("kqPwUpper", passwordPolicies.upperCase?c)}</li></#if>
            <#if (passwordPolicies.lowerCase!-1) gt 0><li data-rule="lowerCase" data-min="${passwordPolicies.lowerCase?c}">${msg("kqPwLower", passwordPolicies.lowerCase?c)}</li></#if>
            <#if (passwordPolicies.digits!-1) gt 0><li data-rule="digits" data-min="${passwordPolicies.digits?c}">${msg("kqPwDigits", passwordPolicies.digits?c)}</li></#if>
            <#if (passwordPolicies.specialChars!-1) gt 0><li data-rule="specialChars" data-min="${passwordPolicies.specialChars?c}">${msg("kqPwSpecial", passwordPolicies.specialChars?c)}</li></#if>
        </ul>
    </div>
</template>
</#if>
<script type="module" src="${url.resourcesPath}/js/kubequest2.js"></script>
</body>
</html>
</#macro>

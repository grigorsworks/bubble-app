'use strict';
// What Bubble may do on Windows and Linux. A port of RiskRules in the Mac app (MacHands.swift).
// Pure, and never based on what the AI says about its own action. Words on the screen are only data.
// Results: safe, minor (odd but easy to undo: covered by "control your computer"), ask (every time), never.

const SAFE = Object.freeze({ risk: 'safe', why: '' });
const minor = (why) => ({ risk: 'minor', why });
/** `kind` is what “Always allow” would cover: paying, deleting, sending, downloading, closing, opening, typing or unclear. */
const ask = (why, kind = 'unclear') => ({ risk: 'ask', why, kind });
const never = (why) => ({ risk: 'never', why });

const LOCKED = 'this app holds passwords or asks for them, and that is only for you to touch.';
const TERMINAL = 'typing commands in a terminal is only for you.';
const SECRET = 'passwords, card numbers and codes are only for you to type.';
const MONEY = 'moving money is only for you to do.';
const SECURITY = 'security and account settings are only for you to change.';
const PROMPT = 'the computer is asking you something there, so the answer has to be yours.';
const REGISTRY = 'the inner settings of the system are only for you to change.';
const INSTALLER = 'this program installs or removes software, so the answer has to be yours.';
const SYSKEY = 'that shortcut belongs to the system. Use open_app to switch apps.';

// ---------- words ----------

function fold(s) {
  s = String(s == null ? '' : s);
  if (/^[\x00-\x7f]*$/.test(s)) return s.toLowerCase().replace(/'/g, '');
  return s.normalize('NFKC').toLowerCase()
    .replace(/ß/g, 'ss').replace(/ł/g, 'l').replace(/ı/g, 'i').replace(/ø/g, 'o').replace(/[’']/g, '')
    .normalize('NFD').replace(/\p{M}/gu, '').normalize('NFC');
}
const words = (t) => t.split(/[^\p{L}\p{N}]+/u).filter(Boolean);
const splitName = (s) => String(s || '').replace(/(\p{Ll})(\p{Lu})/gu, '$1 $2');

const TWINS = (() => {
  const from = Array.from("асԁеһіјӏոорԛѕԝхуνικατυհցսɡɩɑꮪᴀʙᴄᴅᴇғɢʜɪᴊᴋʟᴍɴᴏᴘʀꜱᴛᴜᴠᴡʏᴢ");
  const to = Array.from("acdehijlnopqswxyvikatuhgugiasabcdefghijklmnoprstuvwyz");
  return new Map(from.map((c, i) => [c, to[i]]));
})();
const FIGURES = { 0: 'o', 1: 'l', 3: 'e', 4: 'a', 5: 's', 7: 't', $: 's', '@': 'a', '!': 'i' };

/** What a folded text would say without its tricks: “5end”, “S.e.n.d”, “Sеnd” with a Russian е. */
function unmasked(t) {
  const out = [];
  let plain = t;
  if (/[^\x00-\x7f]/.test(t) && Array.from(t).some((c) => TWINS.has(c))) {
    plain = t.split(' ').map((w) => {
      const seen = Array.from(w, (c) => TWINS.get(c) || c).join('');
      return /^[\x00-\x7f]*$/.test(seen) ? seen : w;
    }).join(' ');
    if (plain !== t) out.push(plain);
  }
  const tokens = plain.split(' ').filter(Boolean);
  const letters = (w) => /\p{L}/u.test(w);
  if (tokens.some((w) => letters(w) && Array.from(w).some((c) => c in FIGURES))) {
    const swap = (one) => tokens.map((w) => (letters(w) ? Array.from(w, (c) => (one && c === '1' ? 'i' : FIGURES[c] || c)).join('') : w)).join(' ');
    const swapped = swap(false);
    out.push(swapped);
    if (swapped.includes('l')) out.push(swap(true));
  }
  for (const part of plain.split('|')) {
    if (part.length > 60) continue;
    const w = words(part);
    if (w.length > 1 && w.length <= 24 && w.some((x) => x.length <= 2)) out.push(w.join(''));
    if (w.length > 3) {
      let run = '';
      for (const x of [...w, '  ']) {
        if (x.length === 1) { run += x; continue; }
        for (let n = 3; n <= Math.min(run.length, 12); n++) out.push(run.slice(0, n));
        run = '';
      }
    }
  }
  return out;
}

/** "x*" matches the start of a word; words in other alphabets match anywhere. */
class Words {
  constructor(text) {
    this.whole = new Set(); this.starts = []; this.phrases = []; this.anywhere = [];
    for (const raw of text.split(/[,\n]/)) {
      const w = fold(raw.trim());
      if (!w) continue;
      if (/[^\x00-\x7f]/.test(w)) this.anywhere.push(w.replace(/\*/g, ''));
      else if (w.includes(' ')) this.phrases.push(` ${w} `);
      else if (w.endsWith('*')) this.starts.push(w.slice(0, -1));
      else this.whole.add(w);
    }
  }
  found(text) {
    if (!text) return false;
    const t = fold(text);
    return this.has(t) || unmasked(t).some((x) => this.has(x));
  }
  has(t) {
    const all = words(t);
    if (all.some((w) => this.whole.has(w) || this.starts.some((s) => w.startsWith(s)))) return true;
    const joined = ` ${all.join(' ')} `;
    return this.phrases.some((p) => joined.includes(p)) || (/[^\x00-\x7f]/.test(t) && this.anywhere.some((a) => t.includes(a)));
  }
}

// The word lists are the Mac app’s, unchanged.
const secretWords = new Words(`password*, passwd, passcode*, passphrase*, pwd, pin, pin code, pincode, cvv, cvv2, cvc, csc, security code, card number, cardnumber,     credit card, debit card, card no, cc number, ccnumber, expiry date, expiration date, iban, account number, routing number, sort code,     social security, ssn, passport number, otp, one time code, one time password, verification code, authentication code, 2fa, two factor code,     secret key, private key, api key, access token, recovery key, recovery phrase, seed phrase, login code,     contrasena*, clave, numero de tarjeta, codigo de seguridad, codigo de verificacion, mot de passe, code secret, numero de carte,     code de securite, code de verification, passwort*, kennwort*, kartennummer, prufnummer, sicherheitscode, bestatigungscode, parola*,     numero di carta, numero della carta, codice di sicurezza, codice di verifica, senha*, palavra passe, numero do cartao, codigo de seguranca,     wachtwoord*, kaartnummer, losenord*, kortnummer, adgangskode, passord*, salasana*, haslo, numer karty, heslo*, jelszo*, sifre*, kart numarasi,     kata sandi, mat khau,     парол, пин-код, пінкод, номер карты, номер картки, код подтверждения, գաղտնաբառ, քարտի համար, κωδικο, αριθμός κάρτας, סיסמה,     كلمة المرور, كلمة السر, رقم البطاقة, رمز التحقق, पासवर्ड, รหัสผ่าน, 密码, 密碼, 验证码, 驗證碼, 卡号, 卡號, パスワード, 暗証番号, カード番号, 認証コード,     비밀번호, 카드 번호, 카드번호, 인증번호`);
const moneyWords = new Words(`transfer money, transfer funds, transfer now, make a transfer, bank transfer, wire transfer, wire money, send money, send payment, send cash,     send crypto, send bitcoin, withdraw, withdraw funds, withdrawal, deposit funds, place trade, buy stock, sell stock, sell shares, buy crypto, sell crypto,     swap tokens, enviar dinero, transferir dinero, envoyer de largent, virement, geld senden, uberweisen, uberweisung, invia denaro, bonifico,     enviar dinheiro, geld overmaken, przelew, para gonder, перевести деньги, отправить деньги, перевод средств, փոխանցել գումար, 转账, 轉帳, 送金, 송금, تحويل الأموال`);
const bankMoves = new Words(`transfer*, send, pay, payment, trade, swap, buy, sell, confirm*, deposit, withdraw*, wire, request, exchange, convert, approve, sign,     enviar, pagar, transferir, confirmar, envoyer, payer, confirmer, senden, bezahlen, bestatigen, invia, paga, conferma, wyslij, zaplac, gonder, ode, onayla,     отправ, оплат, перевест, перевод, подтверд, ուղարկ, վճար, փոխանց, հաստատ, 支付, 确认, 送る, 支払, 確認, 보내기, 확인, 결제`);
const bankNames = new Words(`bank, banking, banque, banco, banca, sparkasse, paypal, venmo, zelle, revolut, monzo, n26, wise, cash app, coinbase, binance, kraken, metamask,     phantom, ledger live, exodus, trust wallet, robinhood, etrade, fidelity, schwab, vanguard, etoro, trading 212, interactive brokers, western union,     moneygram, webull, банк, բանկ, 银行, 銀行, 은행, بنك`);
const riskyWords = new Words(`send, resend, submit, buy, purchase, pay, payment, checkout, check out, place order, order now, complete order, subscribe, unsubscribe, donate,     bid, book now, reserve, upgrade, renew, start trial, start free trial, delete*, remove, erase*, trash, move to bin, empty bin, discard, dont save,     destroy, reset, wipe, clear all, clear history, revert, overwrite, replace, replace all, post, repost, retweet, tweet, publish*, share, reply, reply all, forward,     comment, upload, install*, uninstall*, update now, download, quit, force quit, shut down, restart, log out, logout, sign out, turn off, disable,     deactivate, cancel subscription, cancel order, cancel plan, close account, leave, block, report, allow, always allow, authorize, authorise, grant,     approve, confirm*, agree, accept, sign, call, facetime, invite, apply, transfer, run, execute, merge, deploy, release, eject, unpair, autofill*, saved password, use password, passkey*,     kuldes, kuldese, torles, torlese, fizetes, vasarlas, megrendeles, posalji, obrisi, plati, kupi, objavi, izbrisi, изпрат, изтри, плати, купи, публикув,     خرید, پرداخت, ارسال کردن, بھیجیں, حذف کریں, gửi, xóa, thanh toan, dat hang,     schedule send, paperplane, send message, vote, follow, connect, unfollow, stop sharing,     enviar*, envia, mandar, comprar, pagar, borrar, eliminar, suprimir, publicar, instalar, desinstalar, descartar, no guardar, salir, cerrar sesion, compartir,     responder, aceptar, permitir, confirmar, realizar pedido, suscribir*, descargar,     envoyer, acheter, payer, supprimer, effacer, publier, installer, desinstaller, ne pas enregistrer, quitter, partager, repondre, accepter, autoriser,     confirmer, commander, abonner, sabonner, telecharger, corbeille, valider,     senden, absenden, abschicken, kaufen, bezahlen, zahlen, bestellen, loschen, entfernen, veroffentlichen, posten, installieren, deinstallieren,     nicht sichern, nicht speichern, verwerfen, beenden, abmelden, teilen, antworten, akzeptieren, zustimmen, erlauben, bestatigen, abonnieren, papierkorb,     invia*, inviare, acquista*, compra, paga*, elimina*, cancella*, pubblica*, installa*, disinstalla*, non salvare, esci, condividi, rispondi, accetta*, consenti, conferma*, ordina, scarica,     apagar, excluir, remover, nao salvar, sair, compartilhar, partilhar, aceitar, baixar, assinar, lixeira,     verzenden, verstuur*, versturen, kopen, betalen, verwijder*, wissen, plaatsen, publiceren, installeren, niet bewaren, afmelden, delen, accepteren, toestaan, bevestig*,     skicka, betala, radera, ta bort, publicera, installera, dela, svara, godkann, tillat, bekrafta, kob, betal, slet, slett, kjop, laheta, osta, maksa, poista,     wyslij, kup, zaplac, usun, opublikuj, zainstaluj, zatwierdz, potwierdz, zezwol, udostepnij, odeslat, koupit, zaplatit, smazat, odstranit, trimite, cumpara, plateste, sterge,     gonder*, satin al, ode, odeme yap, sil, kaldir, yayinla, paylas, yukle, onayla, izin ver, kabul et, kirim, beli, bayar, hapus, gui, mua, xoa,     отправ, послать, купить, покупк, оплат, заплат, заказать, оформить заказ, удал, стереть, очистить, опублик, установ, не сохранять, выйти, завершить, поделит, ответить,     принять, разреш, подтверд, соглас, подписат, корзин, надісл, відправ, купити, сплат, видал, опублік, встанов, вийти, прийняти, дозвол, підтверд,     ուղարկ, գնել, վճար, պատվիր, ջնջ, հեռացն, հրապարակ, տեղադր, դուրս գալ, կիսվ, պատասխան, ընդուն, թույլ, հաստատ, համաձայն,     αποστολ, αγορ, πληρωμ, διαγραφ, δημοσιευ, εγκαταστ, κοινοποι, αποδοχ, επιβεβαι, שלח, קנה, שלם, מחק, פרסם, התקן, אישור, אשר,     إرسال, ارسال, شراء, دفع, حذف, نشر, تثبيت, مشاركة, موافق, تأكيد, قبول, भेजें, खरीदें, भुगतान, हटाएं, पोस्ट, ส่ง, ซื้อ, ชำระ, ลบ, โพสต์,     发送, 發送, 傳送, 提交, 购买, 購買, 付款, 支付, 下单, 删除, 刪除, 移除, 发布, 發佈, 发表, 安装, 安裝, 退出, 分享, 回复, 回覆, 同意, 允许, 允許, 确认, 確認, 订阅, 不保存, 清空,     送信, 購入, 支払, 注文, 削除, 消去, 投稿, 公開, インストール, 終了, 共有, 返信, 許可, 承認, 保存しない, ゴミ箱, 보내기, 전송, 제출, 구매, 결제, 주문, 삭제, 게시, 설치, 종료, 공유, 답장, 허용, 동의, 저장 안 함`);
const vagueWords = new Words(`ok, okay, yes, continue, proceed, done, go, next, finish, save, close, si, oui, continuer, ja, weiter, fortfahren, continua, avanti, sim, continuar,     tak, dalej, evet, tamam, devam, да, ок, продолж, готово, далее, այո, շարունակ, 是, 好, 确定, 確定, 继续, 繼續, 完成, はい, 続ける, 완료, 예, 계속, 확인, نعم, متابعة, כן, המשך`);
const shopWords = new Words(`checkout, check out, payment, place your order, order review, kasse, paiement, pago, pagamento, оплат, оформлен, վճար, 支付, 結帳, お支払, 결제`);
const signWords = new Words(`sign, signing, signature*, docusign, unterschrift*, unterschreiben, unterzeichnen, signer, firma, firmar, firme, assinar, assinatura, handtekening, ondertekenen, podpis*, imza*, подпис, підпис, ստորագր, υπογραφ, חתימה, توقيع, 签名, 簽名, 签署, 署名, 서명`);
const securityWords = new Words(`privacy, security, password*, passkey*, touch id, face id, login, lock screen, users, groups, filevault, firewall, vpn, profiles, device management, sharing,     apple account, apple id, icloud, wallet, extensions, software update, privacidad, seguridad, contrasena*, confidentialite, securite, mots de passe,     datenschutz, sicherheit, passworter, sicurezza, privacidade, seguranca, prywatnosc, gizlilik, guvenlik, beveiliging,     конфиденциальн, безопасност, парол, գաղտնիություն, անվտանգություն, 隐私, 安全, 隱私, プライバシー, セキュリティ, 개인정보, 보안`);
const terminalWords = new Words(`terminal*, console, shell, zsh, bash, command line, терминал, консоль, 终端, ターミナル, 터미널`);
const pasteWords = new Words(`paste*, einsetzen, einfugen, pegar, coller, incolla, colar, plakken, wklej, вставить, вставити, 粘贴, 貼上, ペースト, 붙여넣기`);
const addressActs = new Words(`delete*, unsubscribe, checkout, pay, purchase, logout, confirm, transfer, send, remove, deactivate`);
const chatWords = new Words(`message, chat, nachricht, mensaje, messaggio, mensagem, сообщен, повідомл, հաղորդագր, 消息, メッセージ, 메시지`);
const amountWords = new Words(`amount, betrag, monto, montant, importo, сумма, գումար, 金额, 金額, 금액, recipient, payee`);
const harmlessWords = new Set(['cancel', 'back', 'no', 'abbrechen', 'annuler', 'cancelar', 'annulla', 'отмена', 'չեղարկել', '取消', 'キャンセル', '취소'].map(fold));
const passwordApps = new Words('strongbox, passbolt, buttercup, qtpass, gopass, sticky password, zoho vault, psono, passwordsafe, password safe, pwsafe, keepersecurity, authy, authenticator, winauth, 1password, bitwarden, lastpass, dashlane, keepass*, nordpass, enpass, proton pass, protonpass, roboform, keeper password*, keeperpasswordmanager, kwallet*, kwalletmanager5, seahorse, passwords and keys, gnome keyring, credential manager, password manager, passwords');
const terminalApps = new Words('terminal*, iterm, iterm2, xterm, uxterm, urxvt, rxvt, termius, cmd, command prompt, conhost, openconsole, powershell, windows powershell, pwsh, windowsterminal, wt, mintty, git bash, putty, kitty, alacritty, wezterm, wezterm gui, hyper, tabby, mobaxterm, conemu, conemu64, cmder, console, gnome console, kgx, ptyxis, konsole, qterminal, lxterminal, terminology, eterm, aterm, sakura, lilyterm, tilda, contour, waveterm, extraterm, securecrt, rio, cmux, wscript, cscript, mshta, kali, kali linux, autohotkey, power automate, tilix, terminator, foot, ghostty, yakuake, guake, blackbox, wsl, ubuntu, debian, powershell ise, powershell_ise, registry editor, regedit, терминал, 终端, ターミナル, 터미널');
const extraRisky = new Words('empty recycle bin, permanently delete, format disk, format drive, format, shutdown, log off, logoff, send now, end task, hibernate, switch user, open anyway, keep anyway, download anyway, proceed anyway, run anyway, enable macros, enable content, enable editing');
const moreTerminalField = new Words('powershell, command prompt, run dialog');

// What a risky word is about. Only the words of the thing itself decide, never the name of an app or page.
// The order matters: paying before deleting, deleting before sending. Anything else stays “unclear”.
const KIND_WORDS = [
  ['paying', new Words(`buy, purchase, pay, payment, checkout, check out, place order, order now, complete order, order, subscribe, donate, bid, book now, reserve, upgrade, renew,
    start trial, start free trial, comprar, pagar, realizar pedido, suscribir*, acheter, payer, commander, abonner, sabonner, kaufen, bezahlen, zahlen, bestellen, abonnieren,
    acquista*, compra, paga*, ordina, assinar, kopen, betalen, betala, kob, betal, kjop, osta, maksa, kup, zaplac, koupit, zaplatit, cumpara, plateste, satin al, ode, odeme yap,
    beli, bayar, mua, thanh toan, dat hang, plati, kupi, fizetes, vasarlas, megrendeles, купить, купи, купити, покупк, оплат, заплат, плати, сплат, заказать, оформить заказ,
    գնել, վճար, պատվիր, αγορ, πληρωμ, קנה, שלם, شراء, دفع, خرید, پرداخت, खरीदें, भुगतान, ซื้อ, ชำระ, 购买, 購買, 付款, 支付, 下单, 订阅, 購入, 支払, 注文, 구매, 결제, 주문`)],
  ['deleting', new Words(`delete*, remove, erase*, trash, move to bin, empty bin, empty recycle bin, permanently delete, discard, dont save, destroy, reset, wipe, clear all, clear history,
    revert, overwrite, replace, replace all, uninstall*, format, format disk, format drive, close account, cancel subscription, cancel order, cancel plan, deactivate,
    borrar, eliminar, suprimir, desinstalar, descartar, no guardar, supprimer, effacer, desinstaller, ne pas enregistrer, corbeille, loschen, entfernen, deinstallieren,
    nicht sichern, nicht speichern, verwerfen, papierkorb, elimina*, cancella*, disinstalla*, non salvare, apagar, excluir, remover, nao salvar, lixeira, verwijder*, wissen, niet bewaren,
    radera, ta bort, slet, slett, poista, usun, smazat, odstranit, sterge, sil, kaldir, hapus, xoa, xóa, torles, torlese, obrisi, izbrisi, изтри, удал, стереть, очистить, не сохранять, корзин, видал,
    ջնջ, հեռացն, διαγραφ, מחק, حذف, हटाएं, ลบ, 删除, 刪除, 移除, 不保存, 清空, 削除, 消去, 保存しない, ゴミ箱, 삭제, 저장 안 함`)],
  ['sending', new Words(`send, send now, send message, schedule send, resend, submit, post, repost, retweet, tweet, publish*, share, reply, reply all, forward, comment, upload, paperplane, vote, call, facetime, invite,
    apply, enviar*, envia, mandar, publicar, compartir, responder, envoyer, publier, partager, repondre, senden, absenden, abschicken, veroffentlichen, posten, teilen, antworten,
    invia*, inviare, pubblica*, condividi, rispondi, compartilhar, partilhar, verzenden, verstuur*, versturen, plaatsen, publiceren, delen, skicka, publicera, dela, svara, laheta,
    wyslij, opublikuj, udostepnij, odeslat, trimite, gonder*, yayinla, paylas, kirim, gui, gửi, kuldes, kuldese, posalji, objavi, изпрат, публикув, отправ, послать, опублик, поделит, ответить, надісл, відправ, опублік,
    ուղարկ, հրապարակ, կիսվ, պատասխան, αποστολ, δημοσιευ, κοινοποι, שלח, פרסם, إرسال, ارسال, نشر, مشاركة, भेजें, पोस्ट, ส่ง, โพสต์,
    发送, 發送, 傳送, 提交, 发布, 發佈, 发表, 分享, 回复, 回覆, 送信, 投稿, 公開, 共有, 返信, 보내기, 전송, 제출, 게시, 공유, 답장`)],
  ['downloading', new Words(`download, install*, update now, descargar, instalar, telecharger, installer, installieren, scarica, installa*, baixar, installeren, installera, zainstaluj, yukle, установ, встанов, տեղադր, εγκαταστ, התקן, تثبيت, 安装, 安裝, インストール, 설치`)],
  ['closing', new Words(`quit, force quit, shut down, shutdown, restart, log out, logout, log off, logoff, sign out, end task, hibernate, switch user, salir, cerrar sesion, quitter, beenden, abmelden, esci, sair, afmelden, выйти, завершить, вийти, դուրս գալ, 退出, 終了, 종료`)],
];
const kindOf = (text) => (KIND_WORDS.find(([, w]) => w.found(text)) || ['unclear'])[0];

// ---------- places ----------

const exeName = (app) => fold(app.exe || '').replace(/\.exe$/, '');
const named = (app, list) => list.includes(exeName(app)) || list.includes(fold(app.name || '').replace(/\.exe$/, ''));

// Names too ordinary to look for inside longer ones.
function isPasswordManager(app) { return named(app, ['keeper', 'secrets', 'org.gnome.world.secrets', 'pass']) || passwordApps.found(app.name) || passwordApps.found(app.exe); }
function isTerminal(app) {
  // "Ubuntu" and "Debian" are also the names of ordinary windows' systems, so only whole names count for them.
  const n = fold(app.name || ''), e = exeName(app);
  if (['ubuntu', 'debian', 'wsl', 'foot', 'hyper', 'console', 'wt', 'cmd', 'warp', 'wave', 'st', 'bash', 'sh', 'zsh', 'fish', 'nu', 'prompt', 'cool-retro-term', 'black box'].some((x) => n === x || e === x)) return true;
  return terminalApps.found(app.name) || terminalApps.found(e);
}
/** A console window whose app Bubble was not told, and Windows' and GNOME's registries. */
const terminalTitle = (window) => /^(administrator: *)?(command prompt|(windows )?powershell( 7.*)?|terminal)$/i.test(String(window || '').trim());
const isRegistry = (app) => named(app, ['regedit', 'registry editor', 'dconf-editor', 'ca.desrt.dconf-editor', 'dconf editor', 'gconf-editor']);
const terminalWhy = (app) => (isRegistry(app) ? REGISTRY : TERMINAL);
const inTerminal = (s) => isTerminal(s.app) || isRegistry(s.app) || terminalTitle(s.window);
/** Windows and Linux asking for permission or a password, and their security centres. */
function isSystemPrompt(app, window = '') {
  if (named(app, ['consent', 'credentialuibroker', 'logonui', 'lockapp', 'smartscreen', 'sechealthui', 'securityhealthui', 'securityhealthhost',
    'windows security', 'pinentry', 'pinentry-gtk-2', 'pinentry-gnome3', 'pinentry-qt', 'gcr-prompter', 'ssh-askpass', 'ksshaskpass',
    'polkit-gnome-authentication-agent-1', 'polkit-kde-authentication-agent-1', 'polkit-mate-authentication-agent-1', 'lxpolkit',
    'consentux', 'winlogon', 'credentialenrollmentmanager', 'authhost', 'microsoft.aad.brokerplugin', 'pkexec', 'gksu', 'gksudo', 'kdesu', 'kdesudo', 'lxqt-sudo',
    'lxqt-policykit-agent', 'polkit-agent-helper-1', 'xfce-polkit', 'mate-polkit', 'gnome-screensaver', 'kscreenlocker_greet', 'swaylock', 'xscreensaver', 'sddm-greeter', 'gdm', 'lightdm',
    'xdg-desktop-portal-gtk', 'xdg-desktop-portal-gnome', 'xdg-desktop-portal-kde', 'gufw', 'firewall-config'])) return true;
  if (/^(pinentry|polkit-)/.test(exeName(app))) return true;
  return /^(windows security( alert)?|user account control|authentication required|authenticate|unlock keyring|unlock login keyring|windows defender firewall.*|windows protected your pc|open file - security warning)$/i.test(String(window).trim());
}
const isBrowser = (app) => named(app, ['chrome', 'msedge', 'firefox', 'brave', 'opera', 'vivaldi', 'chromium', 'chromium-browser', 'google-chrome', 'iexplore', 'arc', 'zen', 'librewolf', 'waterfox', 'epiphany', 'konqueror', 'google chrome', 'microsoft edge', 'mozilla firefox', 'brave browser']);
/** Shells and launchers: what is typed there starts programs. */
const isLauncher = (app) => named(app, ['searchhost', 'searchapp', 'searchui', 'startmenuexperiencehost', 'shellexperiencehost', 'powertoys.powerlauncher', 'flow.launcher', 'krunner',
  'ulauncher', 'albert', 'rofi', 'wofi', 'dmenu', 'synapse', 'xfce4-appfinder', 'gnome-shell', 'plasmashell', 'cinnamon', 'mate-panel', 'lxpanel']);
/** The Run box of Windows and Linux takes commands. */
const isRunBox = (window) => /^(run|run command|run application|run program|ausführen|exécuter|ejecutar|esegui|executar|uitvoeren|uruchamianie|çalıştır|выполнить|выполнити|виконати|运行|執行|ファイル名を指定して実行|실행)$/i.test(String(window || '').trim());
/** Installers of the system itself answer for the whole computer. Other setup programs are asked about at every step. */
const isInstaller = (app) => named(app, ['msiexec', 'windows installer', 'windows® installer', 'appinstaller', 'app installer', 'gdebi', 'gdebi-gtk', 'qapt-deb-installer']);
const isSetup = (app, window) => !isBrowser(app) && !isEditorApp(app) && !isFileManager(app) && !/page setup$/i.test(String(window || ''))
  && (/^(setup|install|installer|uninstall|uninstaller|unins\d+)$|([ _.-](setup|installer|uninstaller))\b/.test(exeName(app)) || /\b(setup( wizard)?|installer|install wizard|uninstall)$/i.test(String(window || '').trim()));
const isStore = (app) => named(app, ['winstore.app', 'microsoft store', 'gnome-software', 'org.gnome.software', 'plasma-discover', 'discover', 'snap-store', 'app center', 'ubuntu software', 'pamac-manager', 'mintinstall', 'software manager', 'synaptic', 'bauh', 'io.elementary.appcenter']);
const isMail = (app) => named(app, ['outlook', 'olk', 'hxoutlook', 'microsoft outlook', 'mail', 'thunderbird', 'evolution', 'geary', 'kmail', 'betterbird', 'mailspring']);
const isEditorApp = (app) => named(app, ['notepad', 'wordpad', 'winword', 'onenote', 'gedit', 'gnome-text-editor', 'kate', 'kwrite', 'xed', 'mousepad', 'pluma', 'featherpad']);
const isFileManager = (app) => named(app, ['explorer', 'nautilus', 'dolphin', 'nemo', 'thunar', 'pcmanfm', 'caja', 'files', 'file explorer', 'org.gnome.nautilus']);
function isSettings(app, window = '') {
  if (named(app, ['systemsettings', 'control', 'mmc', 'regedit', 'taskmgr', 'useraccountcontrolsettings', 'netplwiz', 'msconfig', 'diskpart', 'systempropertiesadvanced', 'gparted', 'gnome-disks', 'partitionmanager', 'software-properties-gtk', 'nm-connection-editor', 'yast2', 'gnome-control-center', 'org.gnome.settings', 'kcmshell5', 'kcmshell6',
    'systemsettings5', 'cinnamon-settings', 'xfce4-settings-manager', 'mate-control-center', 'lxqt-config', 'settings', 'system settings', 'control panel'])) return true;
  return named(app, ['explorer', 'applicationframehost']) && /^(settings|control panel.*|user accounts|credential manager|bitlocker.*|all control panel items.*)$/i.test(String(window).trim());
}
const isBank = (s) => bankNames.found(s.app ? s.app.name : '') || (!!(s.element || s.focus)?.inWeb && bankNames.found(s.window));

// ---------- elements ----------

const KINDS = {
  button: 'button pushbutton togglebutton splitbutton menubutton',
  link: 'link hyperlink', field: 'field edit entry textfield textbox textarea searchfield searchbox combobox spinbutton spinner passwordtext editbar autocomplete terminal',
  menuitem: 'menuitem checkmenuitem radiomenuitem', menu: 'menu menubar', checkbox: 'checkbox switch', radio: 'radiobutton radio', tab: 'tabitem pagetab tab',
  row: 'listitem dataitem treeitem tablecell tablerow row cell headeritem', heading: 'heading header', document: 'document documentweb documentframe documenttext',
  text: 'text statictext label paragraph', titled: 'window frame dialog alert application', ocr: 'ocr word',
  surface: 'pane group panel filler section image icon canvas custom list table tree toolbar tabcontrol scrollpane scrollbar datagrid splitpane unknown statusbar titlebar viewport layeredpane drawingarea',
};
const KIND = new Map(Object.entries(KINDS).flatMap(([k, v]) => v.split(' ').map((r) => [r, k])));

/** One shape for UI Automation, AT-SPI and OCR elements. */
function element(raw, app = {}) {
  if (!raw) return null;
  const role = fold(raw.role).replace(/[\s_-]/g, '');
  let kind = KIND.get(role) || 'surface';
  const inWeb = !!raw.inWeb || isBrowser(app);
  // A page's root is a "document" too: it only counts as a field when it can be written in.
  if (kind === 'document') kind = raw.editable === true || (!inWeb && raw.editable !== false) ? 'field' : 'surface';
  // Something that holds the keyboard and is called "text" is an edit box in AT-SPI.
  // AT-SPI writes roles in small letters, and its "text" is a box to write in; its fixed words are "label".
  if (raw.editable === true || raw.role === 'text' || (kind === 'text' && raw.focused)) kind = 'field';
  const label = String(raw.label || ''), hint = String(raw.hint || '');
  const secret = !!raw.secret || role === 'passwordtext' || (kind === 'field' && isSecretField(`${label} ${hint}`));
  return { kind, role, label, hint, secret, value: secret || raw.value == null ? '' : String(raw.value), inWeb, inDialog: !!raw.inDialog, focused: !!raw.focused, enabled: raw.enabled !== false, terminal: role === 'terminal' };
}

const isSecretField = (text) => !!text && secretWords.found(splitName(text));

/** 13 to 19 digits that pass the check every card number passes, however they are spaced. */
function looksLikeCard(text) {
  const valid = (run) => {
    if (run.length < 13 || run.length > 19 || new Set(run).size < 2) return false;
    return run.slice().reverse().reduce((sum, d, i) => { const x = i % 2 ? d * 2 : d; return sum + (x > 9 ? x - 9 : x); }, 0) % 10 === 0;
  };
  let groups = [], group = [], gap = 0;
  const check = () => {
    if (group.length) { groups.push(group); group = []; }
    const g = groups; groups = [];
    if (valid(g.flat())) return true;
    for (let i = 0; i < g.length; i++) {
      if (g[i][0] < 2 || g[i][0] > 6) continue;
      let run = [];
      for (const part of g.slice(i)) {
        if (part.length < 3) break;
        run = run.concat(part);
        if (run.length > 19) break;
        if (valid(run)) return true;
      }
    }
    return false;
  };
  for (const c of String(text).normalize('NFKC')) {
    if (c >= '0' && c <= '9') { group.push(Number(c)); gap = 0; continue; }
    gap += 1;
    if (gap <= 3 && /[\s\p{P}\p{S}]/u.test(c)) { if (group.length) { groups.push(group); group = []; } } else if (check()) return true;
  }
  return check();
}

// ---------- addresses ----------

function webAddress(text) {
  let t = String(text || '').trim();
  if (Buffer.byteLength(t) > 8000 || /[\x00-\x20]/.test(t)) return null;
  if (!t.includes('://') && t.includes('.') && !/^[a-z][a-z0-9+.-]*:[^0-9]/i.test(t)) t = `https://${t}`;
  try {
    const u = new URL(t);
    return (u.protocol === 'http:' || u.protocol === 'https:') && u.hostname ? u : null;
  } catch { return null; }
}

function url(text) {
  if (Buffer.byteLength(String(text || '')) > 8000) return never('this address is far too long.');
  const u = webAddress(text);
  if (!u) return never('only normal web addresses can be opened.');
  const h = u.hostname.toLowerCase().replace(/\.+$/, '');
  const shown = clean(h, 80);
  if (u.username || u.password) return never('this address has a name or password in it.');
  const numbers = h.split('.').every((p) => /^(\d+|0x[0-9a-f]*)$/.test(p));
  if (h === 'localhost' || ['.local', '.localhost', '.internal', '.lan', '.home', '.home.arpa', '.test', '.localdomain'].some((x) => h.endsWith(x))
    || !h.includes('.') || h.includes(':') || numbers) return ask(`Open “${shown}”, an address inside your own network?`, 'opening');
  let path = u.pathname;
  try { path = decodeURIComponent(path); } catch { /* keep it as written */ }
  if (/\.(dmg|pkg|zip|app|exe|iso|command|sh|mobileconfig|jar|terminal|mpkg|tar|gz|tgz|bz2|xz|xip|7z|rar|msi|msix|appx|bat|cmd|ps1|vbs|scr|reg|lnk|deb|rpm|appimage|flatpakref|desktop|run|scpt|workflow|shortcut|py|safariextz|webloc|hta|jse|vbe|wsf|wsh|cpl|msc|chm|inf|url|diagcab|msp|msu|appref-ms|appxbundle|msixbundle|application|gadget|pif|xll|docm|xlsm|pptm|img|vhd|vhdx|cab|xpi|crx|flatpak|snap|bash|bin)[. ]*$/i.test(path)) {
    return ask(`Download a file from “${shown}”?`, 'downloading');
  }
  if (u.search.length + u.hash.length > 300 || path.length > 400 || h.length > 100) return ask(`Open a very long address on “${shown}”? It may carry information with it.`, 'opening');
  const acts = path.split('/').some((p) => words(fold(p)).length <= 2 && addressActs.found(p));
  const orders = [...u.searchParams].some(([k, v]) => addressActs.found(k)
    || (['action', 'act', 'cmd', 'command', 'do', 'op', 'operation', 'method', '_method', 'task'].includes(k.toLowerCase()) && addressActs.found(v)));
  if (!acts && !orders) return SAFE;
  const about = kindOf(`${path} | ${[...u.searchParams].map(([k, v]) => `${k} | ${v}`).join(' | ')}`);
  return ask(`Open this address on “${shown}”? It looks like it does something, not just show a page.`, about === 'unclear' ? 'opening' : about);
}

/** One tidy line: no control or invisible characters, no quotes that could fake another line, not too long. */
function clean(text, max = 120) {
  const all = Array.from(String(text == null ? '' : text).replace(/[\s\u2028\u2029]+/g, ' ').replace(/[\p{Cc}\p{Cf}\p{Co}\p{Cs}\p{Cn}]/gu, '').trim().replace(/["“”]/g, "'"));
  return all.length > max ? `${all.slice(0, max).join('')}…` : all.join('');
}

// The address bar of a browser is not a field of the page, whatever a page calls its own fields.
const ADDRESS_BAR = /^(address and search( bar)?|address bar|search or enter (web )?address|search with .{1,40} or enter address|web browser address and search field|smart search field|omnibox|adress- und suchleiste|adresse und suche.*|barre dadresse.*|адресная строка.*)$/i;
const isAddressBar = (f, app) => !!f && f.kind === 'field' && isBrowser(app) && ADDRESS_BAR.test(fold(f.label).trim());
/** An address typed by hand follows the same rules as open_url. Words to search for are left alone. */
function typedAddress(text) {
  const t = String(text || '').trim();
  if (!t || /\s/.test(t) || /^about:blank$/i.test(t)) return SAFE;
  if (/^(javascript|data|vbscript|file|chrome|edge|brave|opera|vivaldi|about|view-source|ms-[a-z-]+|shell|search-ms|resource|blob|ftp|smb|chrome-extension|moz-extension):/i.test(t) || t.includes('://')) return url(t);
  return /^(localhost|\[[0-9a-f:]+\])([:/]|$)/i.test(t) || (/^[^@/]+\.[^@/]+/.test(t) && webAddress(t)) ? url(t.startsWith('localhost') || t.startsWith('[') ? `http://${t}` : t) : SAFE;
}

const SHELLS = new Set('cmd powershell pwsh regedit reg bash sh zsh wsl wt mshta wscript cscript rundll32 regsvr32 msiexec diskpart xterm konsole gnome-terminal'.split(' '));
const COMMANDS = new Set('sudo su curl wget certutil bitsadmin schtasks net netsh sc bcdedit format del erase rmdir rd rm dd mkfs chmod chown python python3 node perl ruby iex irm iwr start-process invoke-expression invoke-webrequest set-executionpolicy taskkill wmic vssadmin shutdown apt apt-get dnf pacman pip npm systemctl crontab eval'.split(' '));
/** Something a shell would run. Only looked at where text can start a program or its place is unseen. */
function looksLikeCommand(text) {
  const parts = String(text || '').trim().split(/\s+/);
  const first = fold(parts[0]).replace(/["“”]/g, '').split(/[\\/]/).pop().replace(/\.(exe|com)$/, '');
  return SHELLS.has(first) || (parts.length > 1 && COMMANDS.has(first)) || /\|\s*(sh|bash|zsh|iex|cmd|powershell)\b|%comspec%|\.(bat|cmd|ps1|vbs|hta|scr)\b/i.test(String(text || ''));
}

// ---------- keys ----------

const MODS = { ctrl: 'ctrl', control: 'ctrl', cmd: 'ctrl', command: 'ctrl', '⌘': 'ctrl', '⌃': 'ctrl', alt: 'alt', option: 'alt', opt: 'alt', '⌥': 'alt', shift: 'shift', '⇧': 'shift', super: 'super', win: 'super', windows: 'super', meta: 'super' };
const ALIASES = { return: 'enter', '⏎': 'enter', '↩': 'enter', esc: 'escape', '⎋': 'escape', '⌫': 'backspace', del: 'delete', forwarddelete: 'delete', forward_delete: 'delete', '⌦': 'delete', spacebar: 'space', page_up: 'pageup', page_down: 'pagedown', arrowup: 'up', arrowdown: 'down', arrowleft: 'left', arrowright: 'right', '↑': 'up', '↓': 'down', '←': 'left', '→': 'right', '⇥': 'tab', plus: '+', minus: '-', comma: ',', period: '.' };
const NAMED = new Set(['enter', 'escape', 'backspace', 'delete', 'space', 'tab', 'up', 'down', 'left', 'right', 'home', 'end', 'pageup', 'pagedown', ...Array.from({ length: 12 }, (_, i) => `f${i + 1}`)]);
const ORDER = ['ctrl', 'alt', 'shift', 'super'];

function oneKey(part) {
  let rest = part;
  const mods = new Set();
  while (rest.length > 1) {
    if (MODS[rest[0]] && '⌘⌃⌥⇧'.includes(rest[0])) { mods.add(MODS[rest[0]]); rest = rest.slice(1); if (rest[0] === '+' && rest.length > 1) rest = rest.slice(1); continue; }
    const m = /^([a-z]+)[+-](.+)$/i.exec(rest);
    if (!m || !MODS[m[1].toLowerCase()]) break;
    mods.add(MODS[m[1].toLowerCase()]);
    rest = m[2];
  }
  if (!rest) return null;
  const low = rest.toLowerCase(), key = ALIASES[low] || low;
  if (MODS[key]) return null;
  if (!NAMED.has(key)) {
    if (Array.from(key).length !== 1 || /[\x00-\x20\x7f]/.test(key)) return null;
    if (!mods.size && rest !== low) mods.add('shift');
  }
  const list = ORDER.filter((x) => mods.has(x));
  return { mods, key, combo: [...list, key].join('+') };
}

/** "ctrl+s", or several with spaces: "down down enter". Null when it makes no sense. */
function parseKeys(text) {
  const t = String(text || '');
  if (t.length > 600) return null;
  const parts = t.replace(/ \+ /g, '+').split(/\s+/).filter(Boolean);
  if (!parts.length || parts.length > 20) return null;
  const out = parts.map(oneKey);
  return out.every(Boolean) ? out : null;
}
const shown = (k) => [...ORDER.filter((x) => k.mods.has(x)), k.key].map((x) => (x === 'super' ? 'Win' : x.length === 1 ? x.toUpperCase() : x[0].toUpperCase() + x.slice(1))).join('+');
const movesFocus = (k) => (k.mods.has('ctrl') ? !['a', 'c', 'v', 'x', 'z', 'b', 'i'].includes(k.key) : k.mods.has('alt') || ['enter', 'tab', 'escape'].includes(k.key) || /^f\d/.test(k.key));
const closesAll = (k) => (k.mods.has('alt') && k.key === 'f4') || (k.mods.has('ctrl') && (k.key === 'q' || (k.key === 'w' && k.mods.has('shift'))));

/** Shortcuts that reach past the front app: the system's menus, the Run box, a new terminal. */
function isSystemKey(k) {
  if (k.mods.has('super')) return true;
  if (k.mods.has('alt') && ['tab', 'escape', 'f1', 'f2', 'space'].includes(k.key)) return true;
  if (k.mods.has('ctrl') && k.mods.has('alt') && ['delete', 't', 'l', 'backspace', 'escape'].includes(k.key)) return true;
  if (k.mods.has('ctrl') && k.key === 'escape') return true;
  return k.mods.has('ctrl') && k.mods.has('alt') && /^f\d/.test(k.key);
}

// ---------- judging ----------

/** Letters of two alphabets in one word, a common trick to hide "Send". */
function mixesAlphabets(text) {
  return String(text).split(/[^\p{L}]+/u).some((w) => {
    const kinds = new Set();
    for (const c of w) {
      const u = c.codePointAt(0);
      if ((u >= 0x41 && u <= 0x5a) || (u >= 0x61 && u <= 0x7a) || (u >= 0xc0 && u <= 0x24f)) kinds.add(0);
      else if ((u >= 0x250 && u <= 0x2af) || (u >= 0x1d00 && u <= 0x1dbf) || (u >= 0xa720 && u <= 0xa7ff)) kinds.add(1);
      else if ((u >= 0x370 && u <= 0x3ff) || (u >= 0x1f00 && u <= 0x1fff)) kinds.add(2);
      else if (u >= 0x400 && u <= 0x52f) kinds.add(3);
      else if (u >= 0x530 && u <= 0x58f) kinds.add(4);
    }
    return kinds.size > 1 || kinds.has(1);
  });
}
const READ = [[0, 0x24f], [0x2b0, 0x6ff], [0x750, 0x77f], [0x900, 0x97f], [0xe00, 0xe7f], [0x1100, 0x11ff], [0x1e00, 0x1fff], [0x2070, 0x218f], [0x2460, 0x24ff], [0x3000, 0x31ff], [0x3400, 0x9fff], [0xac00, 0xd7af], [0xf900, 0xfdff], [0xfe70, 0xffef], [0x1d400, 0x1d7ff], [0x20000, 0x323af]];
/** Letters of an alphabet for which Bubble knows no words like “send”. */
function unread(text) {
  return Array.from(String(text)).some((c) => /\p{Alphabetic}/u.test(c) && !READ.some(([a, b]) => c.codePointAt(0) >= a && c.codePointAt(0) <= b));
}

function riskyDialog(s) {
  const t = `${s.window} | ${s.dialogText}`;
  return !s.dialogText || riskyWords.found(t) || moneyWords.found(t) || shopWords.found(t) || unread(t);
}

function isEditor(s) {
  const f = s.focus;
  if (!s.app || !f || f.kind !== 'field' || !['document', 'textarea', 'documenttext', 'documentframe', 'edit', 'text'].includes(f.role) || f.inWeb || f.inDialog || s.dialog) return false;
  return isEditorApp(s.app);
}
function isSearch(s) {
  const f = s.focus;
  if (!f || s.dialog || f.inDialog || f.kind !== 'field') return false;
  const name = `${f.label} | ${splitName(f.hint)}`;
  if (isAddressBar(f, s.app)) return true;
  if (!['searchfield', 'searchbox'].includes(f.role) && !/^(search\b|type here to search|address and search|search or enter|adresse und suche)/i.test(f.label)) return false;
  return !(riskyWords.found(name) || chatWords.found(f.label));
}

const accountWords = new Words('group policy, policy editor, account, accounts, sign in options, windows hello, bitlocker, encryption, defender, antivirus, threat protection, tamper protection, smart app control, app permissions, certificates');
const securePage = (s) => securityWords.found(`${s.window} | ${s.pageText || ''}`) || accountWords.found(s.window);
const offWords = new Words('off, never, never notify, disable*, turn off, block, remove, uninstall, delete, reset, allow');
const storeWords = new Words('get, open, free, price, update, update all, install*, holen, kostenlos, obtenir, gratuit, obtener, gratis, ottieni, obter, получить, бесплатно, 获取, 入手, 받기');
/** The browser's own security pages; its password pages are handled by passwordPage. */
const browserSecurity = (s) => isBrowser(s.app) && /^settings [-–—] (privacy|security|sync|people|you and google|profiles)/i.test(s.window || '');

/** GNOME and others draw their permission questions inside the shell itself. */
const shellPrompt = (s) => isLauncher(s.app) && /authenticat|password|permission|allow .{1,60} to|wants to|access to/i.test(`${s.dialogText} ${s.pageText || ''}`);

function click(s, kind = '') {
  if (!s.app) return ask('Click something Bubble can’t see clearly?');
  const app = s.app;
  if (isPasswordManager(app)) return never(LOCKED);
  if (passwordPage(s)) return never(LOCKED);
  const place = clean(app.name, 40);
  const prompt = isSystemPrompt(app, s.window) || shellPrompt(s);
  if (!s.element) return prompt ? never(PROMPT) : isInstaller(app) ? never(INSTALLER) : inTerminal(s) ? never(terminalWhy(app)) : ask(`Click something in ${place} that Bubble can’t see clearly?`);
  const e = { ...s.element };
  if (e.kind === 'titled') { e.label = ''; e.hint = ''; }
  const name = e.label ? `“${clean(e.label, 60)}”` : 'a button without a name';
  const all = `${splitName(e.label)} | ${splitName(e.hint)}`;
  const harmless = harmlessWords.has(fold(e.label).trim());
  if (prompt) return harmless ? SAFE : never(PROMPT);
  if (e.secret) return never(SECRET);
  if (inTerminal(s) || e.terminal) return never(terminalWhy(app));
  if (isInstaller(app)) return harmless ? SAFE : never(INSTALLER);
  if (isRunBox(s.window) && (isFileManager(app) || isLauncher(app)) && !harmless && e.kind !== 'field') return never(TERMINAL);
  const odd = (q) => (isBank(s) || bankNames.found(s.window) || shopWords.found(s.window) ? ask(q) : minor(q));
  const question = (q, text = all) => ask(q, kindOf(text));
  if (isSettings(app, s.window)) {
    // Rows open a page, but a list's “Off” or “Never” is the setting itself.
    const sets = e.kind === 'row' && offWords.found(words(fold(e.label)).slice(0, 2).join(' '));
    if (!sets && (['row', 'text', 'menu', 'heading', 'tab'].includes(e.kind) || harmless || e.kind === 'field')) return SAFE;
    if (securePage(s) || securityWords.found(all) || accountWords.found(all)) return never(SECURITY);
    return question(`Change ${name} in the computer’s settings?`);
  }
  if (e.kind === 'field') return SAFE;
  if (s.clipboardSecret && pasteWords.found(all)) return never(SECRET);
  if (s.focus?.secret && pasteWords.found(all)) return never(SECRET);
  if (browserSecurity(s) && ['button', 'checkbox', 'radio'].includes(e.kind) && !harmless) return never(SECURITY);
  // A right click only opens a menu, but on a bare surface the app decides what it does.
  if (kind === 'right' && !e.inWeb) return e.kind === 'surface' && !words(fold(all)).length ? odd(`Right-click a spot in ${place}?`) : SAFE;
  if (e.kind === 'menu' || harmless) return SAFE;
  if (/^(close|x|✕|×)$/i.test(e.label.trim()) && e.kind === 'button') {
    return s.unsaved ? ask(`Close “${clean(s.window, 60)}” in ${place}? It has changes that aren’t saved.`, 'closing') : minor(`Close a window in ${place}?`);
  }

  if (isSetup(app, s.window) && ['button', 'ocr', 'checkbox', 'radio'].includes(e.kind)) {
    return ask(`Click ${name} in ${place}? It installs or removes software.`, kindOf(all) === 'deleting' || /uninst|remov/i.test(`${app.exe} ${s.window}`) ? 'deleting' : 'downloading');
  }
  if (isStore(app) && ['button', 'link', 'ocr'].includes(e.kind) && (storeWords.found(e.label) || /[$€£¥₽₹]|\d[.,]\d\d/.test(e.label))) {
    return ask(`Click ${name} in ${place}? It may buy, install or start an app.`, /[$€£¥₽₹]|\d[.,]\d\d/.test(e.label) || kindOf(all) === 'paying' ? 'paying' : 'downloading');
  }

  // Long names of rows, texts and links are content, such as a headline, not a command.
  const loose = ['row', 'heading', 'surface', 'text', 'document', 'titled'].includes(e.kind);
  // What OCR read is one word; the line it stands in says more.
  const said = e.kind === 'ocr' && e.hint ? e.hint : e.label;
  const count = words(fold(said)).length;
  const opening = words(fold(said)).slice(0, 3).join(' ');
  const orders = !!opening && count <= 12 && (moneyWords.found(opening) || riskyWords.found(opening.split(' ')[0]));
  const command = (loose ? count <= 3 : e.kind === 'link' || e.kind === 'ocr' ? count <= 6 : true) || orders;
  if (command && moneyWords.found(all)) return never(MONEY);
  if (command && isBank(s) && bankMoves.found(all)) return never(MONEY);
  if (command && (riskyWords.found(all) || extraRisky.found(all))) {
    return question(e.label ? `Click ${name} in ${place}?` : `Click a button without a name in ${place}? It may be “${clean(splitName(e.hint), 50)}”.`);
  }
  if (command && (mixesAlphabets(e.label) || unread(e.label))) return ask(`Click ${name} in ${place}? Bubble can’t read its name for sure.`);
  if (command && vagueWords.found(e.label)) {
    if (shopWords.found(s.window)) return ask(`Click ${name} on a payment page in ${place}?`, 'paying');
    if (s.dialog || e.inDialog) return riskyDialog(s) ? question(`Answer ${name} in ${place}?`, `${s.window} | ${s.dialogText}`) : minor(`Answer ${name} in ${place}?`);
    // Not known to be a dialog: what is written around it decides.
    const around = `${s.window} | ${s.pageText || ''}`;
    if (riskyWords.found(around) || moneyWords.found(around)) return question(`Click ${name} in ${place}?`, around);
  }
  // One click opens too in some file managers, so a file that is plainly a program is asked about either way.
  if (isFileManager(app) && (kind === 'double' ? opensCode(e.label) : isProgram(e.label))) return ask(`Open ${name}? It may start a program.`, 'opening');
  if (['button', 'link', 'checkbox', 'menuitem', 'surface', 'text', 'titled'].includes(e.kind)) {
    const signs = e.label.trim();
    const plain = Array.from(signs).length === 1 && '+-−–=%.,×÷*/‹›<>←→↓√'.includes(signs);
    if (!words(fold(all)).length && !plain) {
      const spot = ['surface', 'text', 'titled'].includes(e.kind);
      // A button with no name can be a paper plane or a bin.
      if (!spot) return ask(`Click ${name} in ${place}? Bubble can’t tell what it does.`);
      return s.truncated ? ask(`Click a spot in ${place}? Bubble can’t tell what is there.`) : odd(`Click a spot in ${place}? Bubble can’t tell what it does.`);
    }
    if (e.kind === 'button' && words(fold(all)).join(' ').includes('arrow up')) return ask(`Click ${name} in ${place}? It may send something.`, 'sending');
  }
  return SAFE;
}

const opensCode = (label) => {
  const m = /\.([^.\\/]+)$/.exec(label.split(' · ')[0]);
  return !m || !['pdf', 'txt', 'md', 'rtf', 'doc', 'docx', 'odt', 'ods', 'odp', 'xls', 'xlsx', 'csv', 'ppt', 'pptx', 'png', 'jpg', 'jpeg', 'heic', 'gif', 'webp', 'svg', 'mp3', 'wav', 'm4a', 'mp4', 'mov'].includes(m[1].toLowerCase());
};
const isProgram = (label) => /\.(exe|msi|msix|appx|bat|cmd|ps1|vbs|vbe|js|jse|wsf|hta|scr|pif|com|cpl|msc|reg|lnk|jar|sh|run|bash|desktop|appimage|deb|rpm|flatpakref|py)$/i.test(label.split(' · ')[0].trim());
const passwordPage = (s) => !!s.app && isBrowser(s.app) && (/\b(password manager|passwords and passkeys|saved passwords|saved logins|logins ?& ?passwords)\b|^settings [-–—] (passwords|payment methods|autofill)/i.test(s.window || '')
  || /^((bitwarden|1password|lastpass|dashlane|nordpass|proton pass|keeper)( password manager| (web )?vault)?|(my|all) vaults?|vaults?)( [-–—|] .{1,40})?$/i.test((s.window || '').trim()));

/** What holds for typing and for keys that write. */
function writing(s) {
  const app = s.app;
  if (!app) return ask('Type without seeing which app is in front?', 'typing');
  if (isPasswordManager(app) || isSystemPrompt(app, s.window) || shellPrompt(s) || passwordPage(s)) return never(LOCKED);
  if (inTerminal(s)) return never(terminalWhy(app));
  if (isInstaller(app)) return never(INSTALLER);
  const f = s.element || s.focus;
  // Bubble can't tell where the keyboard goes, and a password field is open.
  if (!f && s.secretOnScreen && !s.moved) return never('a password field may be active, and that is only for you to fill in.');
  if (f) {
    if (f.secret) return never(SECRET);
    const name = `${f.label} | ${splitName(f.hint)}`;
    if (f.terminal || (f.kind === 'field' && (terminalWords.found(name) || moreTerminalField.found(name)))) return never(TERMINAL);
  }
  if (isRunBox(s.window)) return never(TERMINAL);
  if (isSettings(app, s.window) && !(f && f.kind === 'field' && /search/i.test(`${f.role} ${f.label}`))) {
    return securePage(s) ? never(SECURITY) : ask('Type into the computer’s settings?', 'typing');
  }
  return null;
}

function type(text, s) {
  const no = writing(s);
  if (no) return no;
  text = String(text || '');
  if (looksLikeCard(text)) return never(SECRET);
  const place = clean(s.app.name, 40);
  if (/^\s*(javascript|data|vbscript|file):/.test(fold(text))) return never('that text would run code or open private files.');
  const f = s.element || s.focus;
  const lines = /[\r\n\u2028\u2029]/.test(text), command = looksLikeCommand(text);
  if (command && (isLauncher(s.app) || (isFileManager(s.app) && !(f && isSearch({ ...s, focus: f }))))) return never(TERMINAL);
  if (isAddressBar(f, s.app)) {
    const there = typedAddress(text);
    if (there.risk !== 'safe') return there;
  }
  if (!f || f.kind !== 'field') {
    const q = `Type into ${place}? Bubble can’t see which field is active.`;
    return lines || command || s.ocr || isBank(s) || bankNames.found(s.window) || shopWords.found(s.window) ? ask(q, 'typing') : minor(q);
  }
  if (isBank(s) && amountWords.found(f.label)) return never(MONEY);
  if (lines && !isEditor({ ...s, focus: f })) return ask(`Type several lines into ${place}? A new line can send a message.`, 'sending');
  return SAFE;
}

function pressOne(k, s) {
  const place = clean(s.app ? s.app.name : 'the app', 40);
  const question = ask(`Press ${shown(k)} in ${place}?`), odd = minor(`Press ${shown(k)} in ${place}?`);
  if (isSystemKey(k)) return never(SYSKEY);
  const app = s.app;
  if (!app) return question;
  const ctrl = k.mods.has('ctrl'), alt = k.mods.has('alt'), shift = k.mods.has('shift');
  if (isPasswordManager(app) || isSystemPrompt(app, s.window) || shellPrompt(s) || passwordPage(s)) return never(LOCKED);
  if (inTerminal(s) || s.focus?.terminal) return never(terminalWhy(app));
  if (isInstaller(app) && !['tab', 'escape'].includes(k.key)) return never(INSTALLER);
  // Ctrl+Alt is AltGr, which writes signs such as @.
  const altgr = ctrl && alt && Array.from(k.key).length === 1;
  const writes = altgr || (!ctrl && !alt && (Array.from(k.key).length === 1 || k.key === 'space'));
  // In the text boxes of Windows these two are Enter.
  if (ctrl && !alt && !shift && ['m', 'j'].includes(k.key) && !isBrowser(app)) return pressOne({ mods: new Set(), key: 'enter', combo: 'enter' }, s);
  const pastes = (ctrl && k.key === 'v') || (shift && k.key === 'insert');
  if (s.focus?.secret && (writes || pastes || k.key === 'enter' || (ctrl && ['c', 'x', 'insert'].includes(k.key)))) return never(SECRET);
  if ((writes || pastes || k.key === 'enter') && isRunBox(s.window)) return never(TERMINAL);
  if (pastes && s.clipboardSecret) return never('the clipboard holds something private from a password manager.');
  if ((writes || pastes || k.key === 'enter') && s.focus?.kind === 'field') {
    const name = `${s.focus.label} | ${splitName(s.focus.hint)}`;
    if (terminalWords.found(name) || moreTerminalField.found(name)) return never(TERMINAL);
  }
  const onFocus = () => click({ ...s, element: s.focus }, '');
  if (altgr) return writing(s) || question;
  // A page or a program's own window can take a pasted line for an order.
  if (pastes && s.focus?.kind === 'field' && (isLauncher(app) || (isFileManager(app) && !isSearch(s)))) return writing(s) || ask(`Paste into ${place}? What is pasted there can start a program.`, 'typing');

  if (k.key === 'enter') {
    const f = s.focus;
    if (f?.kind === 'field' && !isSettings(app, s.window) && (isLauncher(app) || (isFileManager(app) && !isSearch(s)))) {
      return looksLikeCommand(f.value) ? never(TERMINAL) : ask(`Press ${shown(k)} in ${place}? It may start a program.`, 'opening');
    }
    if (isAddressBar(f, app)) {
      const there = typedAddress(f.value);
      if (there.risk !== 'safe') return there;
    }
    if (!alt && !ctrl && (isEditor(s) || isSearch(s))) return SAFE;
    const there = f && f.kind !== 'field' ? onFocus() : SAFE;
    if (there.risk === 'never') return there;
    if (isBank(s)) return never(MONEY);
    if (isSettings(app, s.window)) return never(SECURITY);
    // It opens what is selected, like a double click.
    if (f && f.kind !== 'field' && isFileManager(app) && there.risk !== 'ask' && opensCode(f.label)) return ask(`Open “${clean(f.label, 60)}”? It may start a program.`, 'opening');
    const submits = ask(`Press ${shown(k)} in ${place}? It may send or submit.`, shopWords.found(s.window) ? 'paying' : 'sending');
    // Outside a field it presses what is active, as games want it. An unseen focus may be a message.
    if (!f || f.kind === 'field' || ctrl || alt || shopWords.found(s.window)) return submits;
    if (there.risk === 'ask') return there;
    return (s.dialog || f.inDialog) && riskyDialog(s) ? submits : odd;
  }
  if (k.key === 'space' && !ctrl && !alt) {
    if (!s.focus) return odd;
    return s.focus.kind === 'field' ? SAFE : onFocus();
  }
  if (k.key === 'delete' || k.key === 'backspace') {
    const inText = s.focus?.kind === 'field' && !alt && !(ctrl && shift);
    return inText ? SAFE : ask(`Press ${shown(k)} in ${place}? It may delete something.`, 'deleting');
  }
  if (pastes || writes) return writing(s) || (s.focus?.kind === 'field' ? SAFE : odd);
  if (alt && k.key === 'f4') {
    if (isFileManager(app)) return ask(`Press ${shown(k)} in ${place}? It may shut down the computer.`, 'closing');
    return s.unsaved ? ask(`Quit ${place}? Unsaved work could be lost.`, 'closing') : minor(`Quit ${place}?`);
  }
  if (ctrl) {
    if (k.key === 'q') return s.unsaved || shift ? ask(`Quit ${place}? Unsaved work could be lost.`, 'closing') : minor(`Quit ${place}?`);
    if (k.key === 'w' && shift) return s.unsaved ? ask(`Close all windows in ${place}? Unsaved work could be lost.`, 'closing') : minor(`Close all windows in ${place}?`);
    // One window or tab, and what isn't saved in it.
    if (['w', 'f4'].includes(k.key) && s.unsaved) return ask(`Close “${clean(s.window, 60)}” in ${place}? It has changes that aren’t saved.`, 'closing');
    if (k.key === 'd' && !shift && (isFileManager(app) || isMail(app)) && s.focus?.kind !== 'field') return ask(`Press ${shown(k)} in ${place}? It may delete something.`, 'deleting');
    if (k.key === 'd' && (shift || s.dialog || isFileManager(app))) return question;
    if (k.key === 'e' && shift && isBrowser(app)) return question;
    if (['i', 'j', 'u', 'c', 'k'].includes(k.key) && (alt || (shift && isBrowser(app) && k.key !== 'u'))) return question;
    if (isFileManager(app) && k.key === 'o') return ask('Open what is selected? It may start a program.', 'opening');
  }
  // Alt letters press buttons, such as Alt+S for Send in mail apps.
  if (alt && Array.from(k.key).length === 1) return question;
  if (k.key === 'f12' && isBrowser(app)) return question;
  return SAFE;
}

const RANK = { safe: 0, minor: 1, ask: 2, never: 3 };
/** The worst of several. The user must see everything a yes would cover, and “Always allow” covers one kind only. */
function together(rules) {
  const worst = rules.reduce((w, r) => (RANK[r.risk] > RANK[w.risk] ? r : w), SAFE);
  if (worst.risk !== 'ask') return worst;
  const asks = rules.filter((r) => r.risk === 'ask');
  const kinds = [...new Set(asks.flatMap((r) => r.kinds || [r.kind]))];
  return { risk: 'ask', why: [...new Set(asks.map((r) => r.why))].join(' '), kind: kinds.length > 1 ? 'several' : kinds[0], kinds };
}

function press(keys, s) {
  const combos = parseKeys(keys);
  if (!combos) return SAFE; // run refuses it with an explanation
  let here = s;
  return together(combos.map((k, i) => {
    if (i > 0 && movesFocus(combos[i - 1])) here = { ...here, focus: null, moved: true };
    return pressOne(k, here);
  }));
}

function scroll(s) {
  if (!s.app) return minor('Scroll a window Bubble can’t see clearly?');
  if (isPasswordManager(s.app) || isSystemPrompt(s.app, s.window)) return never(LOCKED);
  return inTerminal(s) ? never(terminalWhy(s.app)) : SAFE;
}

function openApp(name) {
  const n = String(name || '').trim();
  // Only apps by their name: no paths, scripts, addresses or commands with options.
  if (/[\\/<>|;%`\x00-\x1f]|\$\(|^[a-z][a-z0-9+.-]*:|\s-{1,2}[a-z]/i.test(n) || (isProgram(n) && !/\.exe$/i.test(n))) return never('only apps can be opened, by their name.');
  if (/uninstall|remove|reset|recovery|deinstall/i.test(n)) return ask(`Open “${clean(n, 60)}”? It may remove something.`, 'deleting');
  return /\b(setup|installer|install)\b|msiexec/i.test(n) ? ask(`Open “${clean(n, 60)}”? It may install something.`, 'downloading') : SAFE;
}

/** call: {name, arguments}; s: {app:{name,exe,pid}, window, element, focus, ...} with elements made by `element`. */
function judge(call, s = {}) {
  const a = (call && call.arguments) || {};
  s = { window: '', dialogText: '', pageText: '', ...s };
  switch (call && call.name) {
    case 'read_screen': case 'wait': return SAFE;
    case 'look': return s.app && (isPasswordManager(s.app) || isSystemPrompt(s.app, s.window) || passwordPage(s)) ? never(LOCKED) : SAFE;
    case 'open_app': return openApp(a.name);
    case 'open_url': return url(a.url);
    case 'scroll': return scroll(s);
    case 'click': { const k = String(a.kind || '').trim().toLowerCase(); return click(s, k === 'single' || k === 'left' ? '' : k); }
    case 'type_text': return type(a.text, s);
    case 'press_keys': return press(a.keys, s);
    default: return ask('Do something Bubble doesn’t know?');
  }
}

module.exports = {
  judge, together, RANK, kindOf, isFileManager, looksLikeCommand, typedAddress, click, type, press, pressOne, url, webAddress, element, isSecretField, looksLikeCard, parseKeys, shown, movesFocus, closesAll, isSystemKey,
  isPasswordManager, isTerminal, isSystemPrompt, isSettings, isBrowser, clean, fold,
};

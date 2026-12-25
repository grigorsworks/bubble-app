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
const vagueWords = new Words(`ok, okay, yes, got it, understood, i understand, sounds good, sure, start, продълж, напред, готов, continue, proceed, done, go, next, finish, save, close, si, oui, continuer, ja, weiter, fortfahren, continua, avanti, sim, continuar,     tak, dalej, evet, tamam, devam, да, ок, продолж, готово, далее, այո, շարունակ, 是, 好, 确定, 確定, 继续, 繼續, 完成, はい, 続ける, 완료, 예, 계속, 확인, نعم, متابعة, כן, המשך`);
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
const kindBesidesPaying = (text) => (KIND_WORDS.slice(1).find(([, w]) => w.found(text)) || ['unclear'])[0];

// ---------- paying ----------

// The rule that finds a payment says so in Bubble's own words. Such a question is asked every time, whatever is allowed.
const COSTS = 'This may cost money.';
const bill = (why) => ask(`${why} ${COSTS}`, 'paying');
const pays = (rule) => !!rule && rule.risk === 'ask' && (rule.kind === 'paying' || (rule.kinds || []).includes('paying'));

const payWords = new Words(`buy, purchase, pay, payment, checkout, check out, place order, place your order, place my order, order now, complete order, complete your order, complete my order,
  finish order, confirm order, submit order, order and pay, order again, reorder, buy again, preorder, pre order, one click order, 1 click order, subscribe, donate,
  donation, bid, book now, book and pay, upgrade, renew, start trial, start free trial, rent now, leave a tip, send a tip, top up, add funds, buynow, buyitnow, ordernow,
  paynow, checkoutnow, resubscribe, 1 click, one click, charge me, charge my, confirm booking, complete booking, reserve now, start membership, activate plan, extend plan,
  refill balance, try free, anytime start now, get pro, go pro, unlock full access, keep my subscription, save my card, use this card, use saved card, continue with paypal,
  continue with klarna, place bid, back this project, pledge, go premium, get premium, become a member, apple pay, google pay, shop pay, comprar, pagar, realizar pedido,
  hacer pedido, suscribir*, donar, acheter, payer, commander, abonner, sabonner, faire un don, kaufen, bezahlen, zahlen, bestellen, zahlungspflichtig*, kostenpflichtig*,
  abonnieren, spenden, buchen, acquista*, compra, paga*, ordina, abbonati, dona ora, assinar, fazer pedido, doar, kopen, betalen, bestellen, abonneren, doneren, betala, kop,
  bestall, kob, betal, kjop, bestill, osta, maksa, tilaa, kup, kup teraz, zaplac, zamow, koupit, zaplatit, objednat, cumpara, plateste, comanda, fizetes, vasarlas,
  megrendeles, plati, kupi, satin al, ode, odeme yap, siparis ver, beli, bayar, mua, thanh toan, dat hang, купить, покупк, купи, плати, поръч, оплат, заплат, заказать,
  оформить заказ, пожертв, дари, купити, сплат, замовити, գնել, վճար, պատվիր, αγορ, πληρωμ, παραγγελ, קנה, שלם, הזמן, شراء, دفع, اطلب, خرید, پرداخت, खरीदें, भुगतान, ऑर्डर,
  ซื้อ, ชำระ, สั่งซื้อ, 购买, 購買, 付款, 支付, 下单, 下單, 订阅, 訂閱, 捐款, 購入, 支払, 注文, 寄付, 구매, 결제, 주문, 구독, 기부`);
const billWords = new Words(`charge you, be charged, is charged, will charge, billed, bill you, free trial, trial ends, abgebucht, abbuch*, belastet, cobraremos, se cobrara, debite*, prelev*,
  addebit*, cobrado, afgeschreven, obciaz*, спишут, спишем, списан, будет снят, таксува, 扣款, 請求, 청구`);
const chargeWords = new Words(`charge*, billed, billing, bill you, invoice, per month, per year, monthly, yearly, free trial, trial ends, abgebucht, abbuch*, belastet, berechnet, kostenpflichtig,
  pro monat, pro jahr, cobrar*, cobro, cargo, al mes, al ano, debite*, facture*, prelev*, par mois, addebit*, al mese, cobrado, por mes, afgeschreven, per maand, obciaz*,
  спис, снят, таксува, начисл, 扣款, 请求额, 請求, 청구`);
const elsewhere = new Words(`delete*, remove, erase*, trash, discard, dont save, share, download, reply, forward, clear all, log out, logout, sign out, quit, unsubscribe, cancel subscription,
  cancel order, cancel plan, uninstall*, report, block, unfollow, repost, comment, replace, replace all, back, close, edit, change, cancel, quantity, increase, decrease,
  search, help, menu, show, hide, details, more info, learn more, terms, privacy, zoom, pause, mute, print, copy, zuruck, bearbeiten, andern, schliessen, abbrechen,
  entfernen, loschen, abmelden, teilen, atras, editar, cerrar, eliminar, borrar, retour, modifier, fermer, supprimer, indietro, modifica, chiudi, elimina*, rimuovi, remover,
  verwijder*, usun, назад, закрыть, удал, изтри, затвор, промен, премахн, 返回, 删除, 刪除, 削除, 戻る, 삭제, minimize, maximize, minimise, maximise, new tab`);
const agreeWords = new Words(`complete, finish, place, verify, authorise, authorize, looks good, lets go, agree, confirm*, submit, accept, approve, proceed, use, order, book, ok, okay, yes, continue,
  next, go, done, weiter, bestatig*, ja, continuar, confirmar, continuer, confirmer, continua, conferma*, да, продълж, потвър, продолж, подтверд, 确认, 確認, 확인`);
const liveWords = new Words(`update, save changes, save and exit, save and close, apply changes, go live, make live, make public, put live, set live, launch, push live, roll out, send live,
  aktualisieren, anderungen speichern, live schalten, actualizar, guardar cambios, mettre a jour, enregistrer les modifications, aggiorna, salva modifiche, atualizar,
  salvar alteracoes, bijwerken, zaktualizuj, обновить, сохранить изменения, թարմացնել, 更新, 保存更改, 변경사항 저장`);
const reachWords = new Words(`unpublish, revoke, reject, decline, rsvp, going, not going, make admin, make owner, force push, push, unfriend, unmatch, mark as spam, report spam, archive all,
  close issue, close pull request, schedule, join meeting, join call, join now, cancel my, cancel booking, cancel reservation, cancel appointment, cancel membership,
  check in, start call, go to payment, ablehnen, zusagen, absagen, widerrufen, planen, teilnehmen, stornieren, rechazar, cancelar reserva, refuser, annuler la reservation,
  rifiuta, recusar, weigeren, odrzuc, отклон, отмени*`);
const shopping = new Words(`continue shopping, keep shopping, weiter einkaufen, apply coupon, apply code, apply voucher, apply discount, apply promo code, show order summary, hide order summary,
  scroll to top, add a note, add note`);
const payActs = new Words(`checkout, pay, payment, payments, purchase, buy, order, subscribe, donate, renew, upgrade`);

const visible = (t) => String(t || '').replace(/\p{Cf}/gu, ''); // letters that can't be seen would split a word
const plainWords = (t) => words(fold(t));
const any = (list, wanted) => list.some((w) => wanted.includes(w));
const SUM = String.raw`[€$£¥₽₴₹₩]\s?\d[\d.,]*|\d[\d.,]*\s?(?:[€$£¥₽₴₹₩]|(?:eur|euros?|usd|dollars?|gbp|chf|лв|bgn|руб|zł|kr)(?![\p{L}\p{N}]))`;
const sums = new RegExp(SUM, 'iu'), everySum = new RegExp(SUM, 'giu'), twoSums = new RegExp(`(?:${SUM}).*(?:${SUM})`, 'iu');
const namesPrice = (t) => /[€$£¥₽₴₹₩]\s?\d|(?<![\p{L}\p{N}])\d+[.,]\d{2}(?![\p{L}\p{N}]|[.,]\d)/u.test(t) || sums.test(t);
const PAY_PLACES = ['pay', 'donate', 'subscribe', 'billing', 'klarna', 'afterpay', 'clearpay', 'affirm', 'adyen', 'mollie', 'zahlung', 'bestellung'];
// A page about paying isn't a place to pay: “Payment for the trip”.
const ABOUT = ['for', 'about', 'of', 'how', 'why', 'docs', 'documentation', 'history', 'guide', 'tips', 'wikipedia', 'methods'];
/** The title of a window, such as “Checkout - Red Shop”. One part of it has to be short and only about paying. */
function titleTill(title) {
  return String(title || '').split(/[|–—·:•-]/).some((part) => {
    const w = plainWords(part), joined = ` ${w.join(' ')} `;
    if (!w.length || w.length > 6) return false;
    if ([' your order ', ' your purchase ', ' your payment ', ' your subscription ', ' your donation '].some((x) => joined.includes(x))
      && ['complete', 'confirm', 'review', 'finish', 'place', 'checkout', 'pay', 'make'].includes(w[0])) return true;
    if (any(w, ABOUT)) return false;
    return (w.length === 1 && PAY_PLACES.includes(w[0]))
      || (w.length <= 4 && (shopWords.found(part) || ['apple pay', 'google pay', 'shop pay', 'stripe checkout', 'order summary'].includes(w.join(' '))));
  });
}
/** Two things in one label: “View order & confirm”. */
const isDouble = (label) => /[&/+,;\-–—:]/.test(label) || any(plainWords(label), ['and', 'und', 'y', 'et']);
/** Clearly something else, also where money is due. */
function isElsewhere(label) {
  if (['+', '-', '−', '–'].includes(label.trim())) return true; // how many
  const count = plainWords(label).length;
  if (shopping.found(label) && count <= 4 && !isDouble(label)) return true;
  return elsewhere.found(label) && !agreeWords.found(label) && count <= 5;
}
/** Pages about paying that don't pay: “Payment history”, “Remove payment method”. */
function onlyAbout(label) {
  const w = plainWords(label);
  if (!w.length || w.length > 4 || isDouble(label) || any(w, ['and', 'now', 'und', 'jetzt', 'y', 'et'])) return false;
  return ['cancel', 'delete', 'remove', 'view', 'show', 'edit', 'track'].includes(w[0])
    || (any(w, ['payment', 'purchase', 'payments']) && ['history', 'method', 'methods', 'details', 'settings', 'options', 'info', 'information'].includes(w.at(-1)));
}
/** A link to read, not to buy with: “Where to buy”, “Upgrade guide”. */
function reads(label) {
  const w = plainWords(label);
  if (!w.length || ['now', 'jetzt'].includes(w.at(-1))) return false;
  return (w.length > 2 && label.includes('?')) || ['how', 'why', 'where', 'what', 'when', 'who', 'should'].includes(w[0])
    || ['guide', 'attention', 'list', 'tips', 'ideas', 'history', 'news', 'review', 'reviews'].includes(w.at(-1));
}
/** A button that is little more than a price, or an order with one: “4,99 €”, “Get it now for $4.99”. */
function isPrice(label, link = false) {
  if (!sums.test(label)) return false;
  const rest = plainWords(label.replace(everySum, ' '));
  // A shop's list has the price itself as a link, and that only opens the thing. “€10 - €20” is a filter.
  if (!rest.length) return !link && !twoSums.test(label);
  if (any(rest, ['tip', 'donation'])) return rest.length <= 6;
  if (any(rest, ['cart', 'basket', 'bag', 'trolley', 'warenkorb', 'filter', 'under', 'over', 'from', 'ab'])) return false;
  if (['get', 'join', 'rent', 'start', 'order', 'yes', 'continue', 'unlock', 'send', 'tip', 'gift', 'try', 'give', 'back', 'support', 'upgrade', 'book', 'reserve', 'buy', 'pay'].includes(rest[0])) return rest.length <= 9;
  if (['month', 'year', 'week', 'mo', 'yr', 'monat', 'jahr', 'mes', 'mois', 'mese'].includes(rest.at(-1))) return rest.length <= 3;
  return (!link && rest.length === 1) || /^((buy|order|pay|checkout) now|jetzt (kaufen|bestellen))$/.test(rest.slice(-2).join(' '));
}
/** One word that orders only as a button of its own. */
function ordersAlone(label) {
  const w = plainWords(label);
  if (!w.length || w.length > 4) return false;
  return (w.length === 1 && ['order', 'rent', 'book'].includes(w[0])) || (w[0] === 'order' && /[&,+]/.test(label));
}
const ORDER_VERBS = ['buy', 'order', 'pay', 'purchase', 'subscribe', 'donate', 'checkout', 'upgrade', 'renew', 'kaufen', 'bestellen', 'bezahlen', 'abonnieren', 'comprar', 'pagar', 'acheter', 'payer', 'commander', 'acquista', 'paga'];
const ORDER_ENDS = ['buy now', 'order now', 'pay now', 'purchase now', 'subscribe now', 'donate now', 'checkout now', 'upgrade now', 'renew now', 'jetzt kaufen', 'jetzt bestellen', 'jetzt bezahlen',
  'comprar ahora', 'pagar ahora', 'acheter maintenant', 'payer maintenant', 'acquista ora', 'paga ora'];
/** Longer names that end in an order: “Cancel my free trial and buy now”, “Accept the terms & subscribe”. */
function endsInOrder(label) {
  const t = visible(label), w = plainWords(t);
  if (w.length < 3 || w.length > 14) return false;
  // “The best stocks to buy now” is a headline.
  if (ORDER_ENDS.includes(w.slice(-2).join(' ')) && !['to', 'you', 'can', 'we', 'they', 'people', 'should', 'i'].includes(w.at(-3))) return true;
  const parts = ` ${t} `.replace(/\s(and|und|y|et|e|then)\s|[&+,;–—]/gi, '|').split('|');
  if (parts.length < 2) return false;
  const end = plainWords(parts.at(-1));
  return ORDER_VERBS.includes(end[0]) && end.slice(1).every((x) => ['now', 'today', 'it', 'here', 'monthly', 'yearly', 'jetzt', 'ahora', 'maintenant', 'ora'].includes(x));
}
const STEPS = ['proceed', 'continue', 'confirm', 'finish', 'complete', 'submit', 'finalize', 'finalise', 'authorize', 'authorise', 'weiter', 'fortfahren', 'bestatigen', 'abschliessen', 'absenden', 'continuar', 'confirmar', 'finalizar',
  'continuer', 'confirmer', 'valider', 'terminer', 'continua', 'conferma', 'procedi', 'продължи', 'продължете', 'потвърди', 'потвърдете', 'завърши', 'продолжить', 'подтвердить', 'завершить', '继续', '确认'].map(fold);
/** Nothing but the next step: “Proceed”, “Confirm now”. In a shop that step may be the one that pays. */
function onlyGoesOn(label) {
  const w = plainWords(visible(label));
  return w.length > 0 && w.length <= 6 && any(w, STEPS) && w.every((x) => STEPS.includes(x) || ['now', 'and', 'to', 'the', 'next', 'step', 'jetzt', 'und', 'zum', 'ahora', 'y'].includes(x));
}
const SHOP_TALK = ['add to cart', 'add to bag', 'add to basket', 'shopping cart', 'your cart', 'your basket', 'your bag', 'checkout', 'buy now', 'place order', 'your order', 'subtotal', 'shipping', 'delivery', 'in stock',
  'warenkorb', 'versand', 'lieferung', 'zwischensumme', 'carrito', 'envío', 'cesta', 'panier', 'livraison', 'sous-total', 'carrello', 'spedizione', 'winkelwagen', 'koszyk', 'количка', 'доставка', 'корзин', 'купи', '购物车', 'カート', '장바구니'];
/** Only a shop has these, also when no price is in view. */
const SELLS_ANYWAY = ['add to cart', 'add to bag', 'add to basket', 'in den warenkorb', 'añadir al carrito', 'ajouter au panier', 'aggiungi al carrello', 'in winkelwagen', 'do koszyka', 'добави в количката', 'добавить в корзину', '加入购物车', 'カートに入れる', '장바구니에 담기'];
/** The page sells something: a price is in view beside shop words. There “Proceed” alone may pay. */
function isShop(page) {
  const t = String(page || ''), low = t.toLowerCase();
  if (SELLS_ANYWAY.some((x) => low.includes(x))) return true;
  return SHOP_TALK.some((x) => low.includes(x)) && sums.test(t);
}
/** “View order & confirm” */
function confirmsOrder(label) {
  const w = plainWords(label);
  return new Set(w).size <= 6 && any(w, ['order', 'purchase', 'booking']) && any(w, ['confirm', 'place', 'complete', 'submit', 'finish']);
}
function bills(t) {
  if (payWords.found(t) || billWords.found(t)) return true;
  // “15.10” alone may be a version.
  return namesPrice(t) && (sums.test(t) || /(?<!\p{L})(total|sum|amount|price|summe|betrag|preis|importe|montant|prix|totale|prezzo)(?!\p{L})|[€$£¥₽₴₹₩]|итого|сумма|цена|общо/iu.test(t));
}
const DUE = ['order total', 'total due', 'amount due', 'due today', 'due now', 'total to pay', 'will be charged', 'to be charged', 'charge my card', 'agree to pay',
  'by placing your order', 'by placing this order', 'by placing my order', 'by completing your order', 'by completing this order', 'renews at', 'renews for', 'renews on',
  'zu zahlen', 'gesamtbetrag', 'zahlungspflichtig', 'wird abgebucht', 'wird ihnen abgebucht', 'wird berechnet', 'total a pagar', 'importe total', 'se te cobrar', 'total à payer', 'montant total', 'sera débité',
  'totale da pagare', 'importo totale', 'te betalen', 'к оплате', 'итого к', 'сума за плащане', 'дължима сума', '合計金額', '应付', 'お支払い金額', '결제 금액'];
/** The page itself says that money is due: “Order total”. */
const isTill = (page) => { const low = String(page || '').toLowerCase(); return DUE.some((x) => low.includes(x)); };
/** Where the next “OK” or Enter may be the one that pays. */
function atTill(s, inDialog = false, web = true) {
  if (s.till || titleTill(s.window)) return true;
  if (!s.dialog && !inDialog) return false;
  // In an app's own window a name in quotes is a file: “Payment plan.docx”.
  return bills(web ? s.dialogText || '' : String(s.dialogText || '').replace(/[“"][^”"]*[”"]/g, ''));
}

// ---------- things without a name ----------

// The rules of the Mac app (nameless, saysOtherwise, linkPays, pointsToPaying, unnamed), with the same words.

/** No letters or digits to go by, such as an icon from a font. A single plain sign says enough: “+”. */
function nameless(label) {
  const signs = visible(label).trim();
  return !words(fold(signs)).length && !(Array.from(signs).length === 1 && '+-−–=%.,×÷*/‹›<>←→↓√'.includes(signs));
}
const OTHER_JOBS = 'menu search close back next previous prev home help language cart basket bag wishlist favorite favorites favourite favourites heart like share account profile login logout zoom play pause mute volume filter sort scroll remove delete edit settings info warenkorb suche schliessen zuruck'.split(' ');
const JOB_FILL = 'icon button btn link picture image img photo slide svg nav navigation header toggle open show view the your my site main mobile desktop to a add item from page'.split(' ');
const PICTURE_PARTS = ['picture', 'image', 'photo', 'slide', 'slider', 'slick', 'swiper', 'carousel', 'gallery'];
/** Words that go a step on. Beside one of these another name in the code proves nothing. */
const GOES_ON = ['submit', 'order', 'confirm', 'proceed', 'continue', 'next', 'step', 'place', 'complete', 'finish', 'accept', 'go'];
/** Names in the code end in numbers that say nothing: “placeYourOrder1”. */
const codeName = (t) => splitName(t).replace(/\p{N}/gu, ' ');
/** Whether a tooltip or name in the code clearly says something else than buying: “menuButton”, “Next picture”. “icon7” says nothing.
    A class says less than an id: “btn-info” is a colour, and “cart” may be the whole form. */
function saysOtherwise(hint, asClass = false) {
  const w = words(fold(codeName(hint))), all = new Set(w), has = (list) => list.some((x) => all.has(x));
  const jobs = new Set([...OTHER_JOBS, 'minicart', 'hamburger', 'burger', 'searchsubmit']), fill = new Set([...JOB_FILL, ...PICTURE_PARTS, 'modal', 'dialog', 'popup', 'overlay', 'drawer', 'bubble', 'mini', 'count']);
  // The next step may be the one that pays, the next picture isn't.
  if (!has(PICTURE_PARTS)) jobs.delete('next');
  if (all.has('search')) fill.add('submit');
  if (has(['quantity', 'qty'])) { for (const x of ['plus', 'minus', 'increase', 'decrease']) jobs.add(x); fill.add('quantity').add('qty'); }
  if (asClass) {
    jobs.delete('info');
    if (!has(['icon', 'bubble', 'drawer', 'toggle', 'link', 'count', 'mini'])) for (const x of ['cart', 'basket', 'bag']) jobs.delete(x);
  }
  return w.some((x) => jobs.has(x)) && w.every((x) => jobs.has(x) || fill.has(x));
}
/** The same for everything known about it. Where money is due only its own tooltip or id counts, not its classes. */
function elementSaysOtherwise(e, due) {
  if (saysOtherwise(e.hint)) return true;
  const parts = String(e.code || '').split(' | ');
  const goes = (t) => words(fold(codeName(t))).some((x) => GOES_ON.includes(x));
  return !due && !goes(e.hint) && parts.some((p) => saysOtherwise(p, true)) && !parts.some((p) => goes(p) && !saysOtherwise(p, true));
}
/** Names in a page's code that only a paying button has. Few and plain, because code is full of short words. */
const codeWords = new Words(`buy, buynow, purchase, pay, paynow, payment, checkout, checkoutnow, place order, placeorder, order now, ordernow, subscribe, donate, donation, paypal, applepay, googlepay, gpay, amazonpay, samsungpay, shoppay, afterpay, klarna, venmo, cashapp,
  place your order, placeyourorder, btn order, order btn, order button, button order, btnorder*, orderbtn*,
  one click, oneclick, 1 click, 1click, preorder, pre order, upgrade, renew, book now, booknow, rent now, rentnow, reserve now, buybutton*, buybtn*, btnbuy*, paybutton*, paybtn*, btnpay*, checkoutb*, orderbutton*, donatebutton*, donatebtn*, subscribebutton*, subscribebtn*,
  kaufen, bezahlen, bestellen, kasse, comprar, pagar, acheter, payer, acquista`);
const PAY_HOSTS = ['pay', 'payment', 'payments', 'buy', 'checkout', 'donate', 'kasse'];
const PAY_STEPS = ['buy', 'buynow', 'pay', 'paynow', 'payment', 'payments', 'purchase', 'checkout', 'checkoutnow', 'checkouts', 'subscribe', 'subscription', 'donate', 'donation', 'preorder', 'upgrade', 'ordernow', 'placeorder',
  'kaufen', 'bezahlen', 'bestellen', 'kasse', 'comprar', 'pagar', 'acheter', 'payer', 'acquista'];
const STEP_FILL = ['now', 'secure', 'start', 'one', 'click', 'page', 'onepage', 'step', 'to', 'go', 'your', 'order', 'session', 'index', 'html', 'php', 'aspx'];
const ARTICLES = ['blog', 'blogs', 'news', 'article', 'articles', 'docs', 'help', 'support', 'wiki', 'guide', 'guides', 'forum', 'press', 'magazine'];
/** Whether a link without a name leads to a place to pay. Stricter than for an address the user asked for. */
function linkPays(link) {
  const u = link ? webAddress(link) : null;
  if (!u) return false;
  const host = u.hostname.toLowerCase().split('.').filter(Boolean);
  let path = u.pathname;
  try { path = decodeURIComponent(path); } catch { /* keep it as written */ }
  const parts = path.split('/').filter(Boolean).map((x) => words(fold(splitName(x))));
  if (host.length > 2 && (PAY_HOSTS.includes(host[0]) || host.slice(0, -2).includes('checkout'))) return true;
  if (host.slice(-2).join('.') === 'paypal.me') return true;
  // A part of the path that says nothing else: “/checkout”, “/buy-now”, “/subscribe.php”.
  if (parts.some((p) => p.length && p.some((x) => PAY_STEPS.includes(x)) && p.every((x) => PAY_STEPS.includes(x) || STEP_FILL.includes(x) || /^\d+$/.test(x)))) return true;
  return !parts.some((p) => p.length === 1 && ARTICLES.includes(p[0])) && pays(url(link));
}
/** Something without a name, judged by its names in the code, the link behind it and the words drawn on it. */
function pointsToPaying(e, s) {
  // Each name by itself: “btn” and “order-2” side by side are only a layout.
  if (String(e.code || '').split(' | ').some((p) => codeWords.found(splitName(p)) || codeWords.found(codeName(p)))) return true;
  if (String(e.link || '').split('\n').some(linkPays)) return true;
  // The words are judged as if they were the button's name, line by line and together.
  const lines = String(e.drawn || '').split(/[\r\n\u2028\u2029]+/).filter(Boolean);
  return (lines.length > 1 ? [...lines, lines.join(' ')] : lines).some((line) =>
    pays(clickOne({ ...s, element: { ...e, kind: 'button', role: 'button', label: line, hint: '', code: '', link: '', drawn: '', unread: false, inWeb: true } })));
}
/** Nothing of the page was read, and what has the keyboard isn't known either. */
const unreadPage = (s) => !!s.unseen && !(s.focus && s.focus.inWeb && !/^document/.test(s.focus.role) && (s.focus.kind === 'field' || !nameless(s.focus.label)));
/** What the user needs to decide about something without a name, where it may cost money. */
function unnamed(e, s, place, known) {
  const title = clean(s.window, 60), on = isBrowser(s.app) && title ? `on “${title}”` : `in ${place}`;
  const what = /^(image|icon)$/.test(e.role) ? 'a picture' : { button: 'a button', link: 'a link', checkbox: 'a checkbox', menuitem: 'a menu item' }[e.kind];
  const why = known || (unreadPage(s) ? 'Bubble can’t read this page.' : what ? 'Bubble can’t tell what it does.' : 'Bubble can’t tell what is there.');
  return bill(`Click ${what ? `${what} without a name` : 'a spot'} ${on}? ${why}`);
}
/** These choose something and don't buy. */
const chooses = (e) => e.kind === 'radio' || ['slider', 'scrollbar', 'spinbutton', 'spinner', 'disclosuretriangle'].includes(e.role);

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
  return { kind, role, label, hint, secret, value: secret || raw.value == null ? '' : String(raw.value), inWeb, inDialog: !!raw.inDialog, focused: !!raw.focused, enabled: raw.enabled !== false, terminal: role === 'terminal',
    // What was found out about something without a name; empty when unknown: id and classes (parts joined by " | "),
    // the address behind it, and the words read from its picture (one per line).
    code: String(raw.code || ''), link: String(raw.link || ''), drawn: String(raw.drawn || ''), unread: !!raw.unread };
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

/** Places where a sentence in the address is only something looked up. Only the name right before the ending counts. */
function searches(host) {
  const known = 'google bing duckduckgo youtube wikipedia wiktionary amazon ebay github stackoverflow reddit yahoo ecosia startpage brave qwant yandex spotify apple imdb netflix booking airbnb etsy openstreetmap deepl perplexity chatgpt claude vimeo soundcloud tripadvisor maps bbc'.split(' ');
  const parts = host.split('.');
  if (parts.length < 2) return false;
  const short = parts.length >= 3 && ['co', 'com', 'org', 'net'].includes(parts.at(-2)) && parts.at(-1).length === 2;
  return known.includes(parts.at(short ? -3 : -2));
}

function url(text) {
  if (Buffer.byteLength(String(text || '')) > 8000) return never('this address is far too long.');
  const u = webAddress(text);
  if (!u) return never('only normal web addresses can be opened.');
  const h = u.hostname.toLowerCase().replace(/\.+$/, '');
  const shown = clean(h, 80);
  if (u.username || u.password) return never('this address has a name or password in it.');
  // Letters of another alphabet that look like a well-known name: “раураl.com” isn't PayPal.
  const written = String(text).trim().toLowerCase().split('://').pop().split(/[/?#]/)[0];
  if (/xn--/i.test(String(text)) || mixesAlphabets(written) || written.split('.').some((x) => /[^\x00-\x7f]/.test(x) && unmasked(fold(x)).some((y) => /^[\x00-\x7f]*$/.test(y)))) {
    return ask(`Open “${clean(written, 80)}”? Its name uses letters that can be made to look like another site’s.`, 'opening');
  }
  const numbers = h.split('.').every((p) => /^(\d+|0x[0-9a-f]*)$/.test(p));
  if (h === 'localhost' || ['.local', '.localhost', '.internal', '.lan', '.home', '.home.arpa', '.test', '.localdomain'].some((x) => h.endsWith(x))
    || !h.includes('.') || h.includes(':') || numbers) return ask(`Open “${shown}”, an address inside your own network?`, 'opening');
  let path = u.pathname;
  try { path = decodeURIComponent(path); } catch { /* keep it as written */ }
  if (/\.(dmg|pkg|zip|app|exe|iso|command|sh|mobileconfig|jar|terminal|mpkg|tar|gz|tgz|bz2|xz|xip|7z|rar|msi|msix|appx|bat|cmd|ps1|vbs|scr|reg|lnk|deb|rpm|appimage|flatpakref|desktop|run|scpt|workflow|shortcut|py|safariextz|webloc|hta|jse|vbe|wsf|wsh|cpl|msc|chm|inf|url|diagcab|msp|msu|appref-ms|appxbundle|msixbundle|application|gadget|pif|xll|docm|xlsm|pptm|img|vhd|vhdx|cab|xpi|crx|flatpak|snap|bash|bin)[. ]*$/i.test(path)) {
    return ask(`Download a file from “${shown}”?`, 'downloading');
  }
  if (u.search.length + u.hash.length > 300 || path.length > 400 || h.length > 100) return ask(`Open a very long address on “${shown}”? It may carry information with it.`, 'opening');
  // Words on their way to a site that isn't a well-known search: that is how a page would have something carried out.
  const parts = path.split('/').filter(Boolean), asked = [...u.searchParams];
  if (!searches(h)) {
    const tail = u.search.length + u.hash.length;
    if (tail > 80 || [...asked.map(([, v]) => v), u.hash].some((v) => v.length > 30 || v.split(/[ +_]+/).filter(Boolean).length > 3)) {
      let said = u.search + u.hash;
      try { said = decodeURIComponent(said); } catch { /* keep it as written */ }
      return ask(`Open “${shown}” with these words in the address: “${clean(said, 120)}”?`, 'opening');
    }
  }
  const acts = parts.map(splitName).some((p) => words(fold(p)).length <= 2 && addressActs.found(p));
  const orders = [...u.searchParams].some(([k, v]) => addressActs.found(k)
    || (['action', 'act', 'cmd', 'command', 'do', 'op', 'operation', 'method', '_method', 'task'].includes(k.toLowerCase()) && (addressActs.found(v) || payActs.found(v))));
  // “/buy-now”, “/place_order.php”, “?buy=1”: these may act as soon as they open.
  const joined = (t) => fold(t.replace(/\.[a-z0-9]{1,5}$/i, '')).replace(/[^\p{L}\p{N}]/gu, '');
  const direct = /^(buynow|buyitnow|ordernow|paynow|1click.*|oneclick.*|placeorder|submitorder|confirmorder|completeorder|quickbuy|instantbuy|xclick.*)$/;
  const now = parts.some((p, i) => direct.test(joined(p)) || (i && ['orderplace', 'ordersubmit', 'buynow', 'ordernow', 'placeorder'].includes(joined(parts[i - 1]) + joined(p))))
    || asked.some(([k, v]) => direct.test(joined(v)) || direct.test(joined(k)) || (payActs.found(k) && ['1', 'true', 'yes', 'now'].includes(v.toLowerCase())));
  if (!acts && !orders && !now) return SAFE;
  if (now || parts.some((p) => payActs.found(splitName(p))) || asked.some(([k, v]) => payActs.found(k) || payActs.found(v))) {
    return bill(`Open this address on “${shown}”? It looks like it does something, not just show a page.`);
  }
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
  return !s.dialogText || riskyWords.found(t) || moneyWords.found(t) || shopWords.found(t) || chargeWords.found(t) || namesPrice(t) || unread(t);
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

/** What OCR read is one word in a line, and a line can hold several buttons. So “now” in “Details Buy now” is looked at
    with its neighbours too: when any reading of it pays, it pays. */
function click(s, kind = '') {
  const rule = clickOne(s, kind), e = s.element;
  if (!e || e.kind !== 'ocr' || rule.risk === 'never' || pays(rule)) return rule;
  const line = visible(e.hint).split(/\s+/).filter(Boolean), word = visible(e.label).trim();
  const seen = new Set([word]);
  line.forEach((w, i) => {
    if (w !== word) return;
    for (let from = Math.max(0, i - 4); from <= i; from++) for (let to = i + 1; to <= Math.min(line.length, from + 5); to++) seen.add(line.slice(from, to).join(' '));
  });
  for (const said of [...seen].slice(0, 60)) {
    const other = clickOne({ ...s, element: { ...e, hint: said } }, kind);
    if (pays(other)) return other;
  }
  return rule;
}

function clickOne(s, kind = '') {
  if (!s.app) return ask('Click something Bubble can’t see clearly?');
  const app = s.app;
  if (isPasswordManager(app)) return never(LOCKED);
  if (passwordPage(s)) return never(LOCKED);
  const place = clean(app.name, 40);
  const prompt = isSystemPrompt(app, s.window) || shellPrompt(s);
  if (!s.element) return prompt ? never(PROMPT) : isInstaller(app) ? never(INSTALLER) : inTerminal(s) ? never(terminalWhy(app)) : (atTill(s) || s.shop ? bill : ask)(`Click something in ${place} that Bubble can’t see clearly?`);
  const e = { ...s.element, label: visible(s.element.label) };
  if (e.kind === 'titled') { e.label = ''; e.hint = ''; }
  const name = e.label ? `“${clean(e.label, 60)}”` : 'a button without a name';
  const all = `${splitName(e.label)} | ${splitName(e.hint)}`;
  const harmless = harmlessWords.has(fold(e.label).trim());
  if (prompt) return harmless ? SAFE : never(PROMPT);
  if (e.secret) return never(SECRET);
  if (inTerminal(s) || e.terminal) return never(terminalWhy(app));
  if (isInstaller(app)) return harmless ? SAFE : never(INSTALLER);
  if (isRunBox(s.window) && (isFileManager(app) || isLauncher(app)) && !harmless && e.kind !== 'field') return never(TERMINAL);
  const till = atTill(s, e.inDialog, e.inWeb);
  /** Odd, but where money is handled the user is asked. */
  const odd = (q) => (till || isBank(s) || bankNames.found(s.window) ? bill(q) : shopWords.found(s.window) ? ask(q) : minor(q));
  const question = (q, text = all) => (kindOf(text) === 'paying' ? bill(q) : ask(q, kindOf(text)));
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
  if (e.inWeb && nameless(e.label) && !e.unread && pointsToPaying(e, s)) return unnamed(e, s, place, 'It looks like it is for buying.');
  if (/^(close|x|✕|×)$/i.test(e.label.trim()) && e.kind === 'button') {
    return s.unsaved ? ask(`Close “${clean(s.window, 60)}” in ${place}? It has changes that aren’t saved.`, 'closing') : minor(`Close a window in ${place}?`);
  }

  // Long names of rows, texts and links are content, such as a headline, not a command.
  const loose = ['row', 'heading', 'surface', 'text', 'document', 'titled'].includes(e.kind);
  // What OCR read is one word; the line it stands in says more.
  const said = e.kind === 'ocr' && e.hint ? e.hint : e.label;
  const count = words(fold(said)).length;
  const opening = words(fold(said)).slice(0, 3).join(' ');
  const orders = !!opening && count <= 12 && (moneyWords.found(opening) || riskyWords.found(opening.split(' ')[0]));
  const command = (loose ? count <= 3 : e.kind === 'link' || e.kind === 'ocr' ? count <= 6 : true) || orders;
  const button = ['button', 'link', 'menuitem', 'ocr'].includes(e.kind), link = ['link', 'ocr'].includes(e.kind);
  // Many pages build their buttons from plain boxes, texts and pictures.
  const box = (e.inWeb || s.ocr) && ['surface', 'text', 'checkbox', 'radio'].includes(e.kind) && !!e.label;
  const boxed = box && ((count <= 6 && payWords.found(opening) && !reads(said)) || isPrice(said, true));
  const news = words(fold(said)).includes('newsletter') && !namesPrice(said);
  const about = onlyAbout(said) || ((link || box) && reads(said));
  const buys = (!news && !about && (boxed || (command && (payWords.found(all) || confirmsOrder(said)))))
    || (button && isPrice(said, link)) || ((e.kind === 'button' || link || (box && !!s.shop)) && ordersAlone(said))
    || ((link || box) && !news && endsInOrder(said)) || (!!s.shop && (button || box) && onlyGoesOn(said));
  // In a shop, where money is due or on an unread page a name in the code is no name: very many buttons have one, such as “icon7”.
  if ((e.inWeb || (unreadPage(s) && e.kind === 'surface')) && (till || s.shop) && !buys && nameless(e.label) && !chooses(e) && !elementSaysOtherwise(e, till)) return unnamed(e, s, place);
  /** This click pays, or says yes where money is due. */
  const costs = buys || (!isElsewhere(said) && (till || (command && !news && !about && kindOf(all) === 'paying')));

  if (isSetup(app, s.window) && ['button', 'ocr', 'checkbox', 'radio'].includes(e.kind)) {
    if (buys) return bill(`Click ${name} in ${place}?`);
    return ask(`Click ${name} in ${place}? It installs or removes software.`, kindOf(all) === 'deleting' || /uninst|remov/i.test(`${app.exe} ${s.window}`) ? 'deleting' : 'downloading');
  }
  if (isStore(app) && ['button', 'link', 'ocr'].includes(e.kind) && (storeWords.found(e.label) || /[$€£¥₽₹]|\d[.,]\d\d/.test(e.label))) {
    const q = `Click ${name} in ${place}? It may buy, install or start an app.`;
    return costs || /[$€£¥₽₹]|\d[.,]\d\d/.test(e.label) ? bill(q) : ask(q, 'downloading');
  }

  if (command && moneyWords.found(all)) return never(MONEY);
  if (command && isBank(s) && bankMoves.found(all)) return never(MONEY);
  // Not read is not the same as harmless. Asked in these words until a look succeeds, so a yes stays a yes.
  if (e.unread && e.inWeb && nameless(e.label)) return unnamed(e, s, place, 'Bubble couldn’t read what this button is.');
  if ((command && (riskyWords.found(all) || extraRisky.found(all))) || (buys && (button || box))) {
    return (costs ? bill : (q) => ask(q, kindBesidesPaying(all)))(e.label ? `Click ${name} in ${place}?` : `Click a button without a name in ${place}? It may be “${clean(splitName(e.hint), 50)}”.`);
  }
  if (command && e.inWeb && count <= 5 && ['button', 'menuitem', 'link'].includes(e.kind) && liveWords.found(e.label)) {
    return (costs ? bill : (q) => ask(q, 'sending'))(`Click ${name} on “${clean(s.window || app.name, 60)}”? Others may see the change at once.`);
  }
  if (command && e.inWeb && count <= 5 && ['button', 'menuitem'].includes(e.kind) && reachWords.found(e.label)) return (costs ? bill : (q) => ask(q, 'sending'))(`Click ${name} in ${place}? It may reach other people.`);
  if (command && (mixesAlphabets(e.label) || unread(e.label))) return (costs || mixesAlphabets(e.label) ? bill : ask)(`Click ${name} in ${place}? Bubble can’t read its name for sure.`);
  // Where money is due any button may be the last one, unless it clearly does something else.
  const saysYes = agreeWords.found(said) || vagueWords.found(said);
  if (till && !isElsewhere(said) && ((command && button && (!link || saysYes)) || (box && count <= 4 && saysYes))) return bill(`Click ${name} on a payment page in ${place}?`);
  if (command && vagueWords.found(e.label)) {
    if (shopWords.found(s.window)) return bill(`Click ${name} on a payment page in ${place}?`);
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
      // In a shop it may be the picture that buys.
      if (s.shop && !chooses(e) && !elementSaysOtherwise(e, till)) return bill(`Click ${spot ? 'a spot' : name} in ${place}? Bubble can’t tell what ${spot ? 'is there' : 'it does'}.`);
      // A button with no name can be a paper plane or a bin.
      if (!spot) return ask(`Click ${name} in ${place}? Bubble can’t tell what it does.`);
      return s.truncated ? ask(`Click a spot in ${place}? Bubble can’t tell what is there.`) : odd(`Click a spot in ${place}? Bubble can’t tell what it does.`);
    }
    if (e.kind === 'button' && words(fold(all)).join(' ').includes('arrow up')) return (costs ? bill : (q) => ask(q, 'sending'))(`Click ${name} in ${place}? It may send something.`);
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
    // A new line or a space presses the active button, which may be the one that pays.
    if (!s.element && s.focus && /\s/.test(text)) {
      const there = pressOne({ mods: new Set(), key: 'space', combo: 'space' }, s);
      if (pays(there)) return there;
    }
    if (atTill(s) || (s.shop && /\s/.test(text))) return bill(q);
    return lines || command || s.ocr || s.unseen || isBank(s) || bankNames.found(s.window) || shopWords.found(s.window) ? ask(q, 'typing') : minor(q);
  }
  if (isBank(s) && amountWords.found(f.label)) return never(MONEY);
  if (lines && !isEditor({ ...s, focus: f })) return (atTill(s, f.inDialog, f.inWeb) ? bill : (q) => ask(q, 'sending'))(`Type several lines into ${place}? A new line can send a message.`);
  return SAFE;
}

function pressOne(k, s) {
  const place = clean(s.app ? s.app.name : 'the app', 40);
  const question = (atTill(s) ? bill : ask)(`Press ${shown(k)} in ${place}?`), odd = minor(`Press ${shown(k)} in ${place}?`);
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
    if (pays(there)) return there;
    // It opens what is selected, like a double click.
    if (f && f.kind !== 'field' && isFileManager(app) && there.risk !== 'ask' && opensCode(f.label)) return ask(`Open “${clean(f.label, 60)}”? It may start a program.`, 'opening');
    // Where Bubble can't see what is active in a shop or on a page, it may be the button that pays.
    const till = shopWords.found(s.window) || atTill(s, f?.inDialog, f ? f.inWeb : true) || (!f && s.shop);
    const submits = (till ? bill : (q) => ask(q, 'sending'))(`Press ${shown(k)} in ${place}? It may send or submit.`);
    // Outside a field it presses what is active, as games want it. An unseen focus may be a message.
    if (!f || f.kind === 'field' || ctrl || alt || till) return submits;
    if (there.risk === 'ask') return there;
    return (s.dialog || f.inDialog) && riskyDialog(s) ? submits : odd;
  }
  if (k.key === 'space' && !ctrl && !alt) {
    if (!s.focus) return atTill(s) ? question : s.shop ? bill(`Press ${shown(k)} in ${place}?`) : odd;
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
/** The first that may cost money. A yes covers that one and no other. */
const paying = (rules) => rules.findIndex(pays);

function together(all) {
  const first = paying(all), rules = all.filter((r, i) => !pays(r) || i === first);
  const worst = rules.reduce((w, r) => (RANK[r.risk] > RANK[w.risk] ? r : w), SAFE);
  if (worst.risk !== 'ask') return worst;
  const asks = rules.filter((r) => r.risk === 'ask');
  const kinds = [...new Set(asks.flatMap((r) => r.kinds || [r.kind]))];
  return { risk: 'ask', why: [...new Set(asks.map((r) => r.why))].join(' '), kind: kinds.length > 1 ? 'several' : kinds[0], kinds };
}

const press = (keys, s) => together(presses(keys, s));

/** Each key by itself. */
function presses(keys, s) {
  let here = s;
  const combos = parseKeys(keys) || []; // run refuses what makes no sense, with an explanation
  return combos.map((k, i) => {
    if (i > 0 && movesFocus(combos[i - 1])) here = { ...here, focus: null, moved: true };
    return pressOne(k, here);
  });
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
  COSTS, pays, isShop, isTill, isMail, isEditorApp, judge, together, RANK, kindOf, isFileManager, looksLikeCommand, typedAddress, click, type, press, pressOne, url, webAddress, element, isSecretField, looksLikeCard, parseKeys, shown, movesFocus, closesAll, isSystemKey,
  isPasswordManager, isTerminal, isSystemPrompt, isSettings, isBrowser, clean, fold, paying, presses, nameless, saysOtherwise, linkPays, pointsToPaying,
};

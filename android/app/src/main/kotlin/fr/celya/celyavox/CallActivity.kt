package fr.celya.celyavox

import android.animation.ValueAnimator
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Build
import android.text.TextUtils
import android.view.animation.DecelerateInterpolator
import android.widget.FrameLayout
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import android.os.Bundle
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Log
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity

/**
 * Minimal native call UI displayed over lock screen. No Flutter dependency.
 */
class CallActivity : AppCompatActivity() {

    private var ringtone: Ringtone? = null
    private var mediaPlayer: MediaPlayer? = null
    private var ringFocusRequest: AudioFocusRequest? = null
    private var vibrator: Vibrator? = null
    private var isRinging = false
    private var titleView: TextView? = null
    private var subtitleView: TextView? = null
    private var avatarInitialsView: TextView? = null
    private var avatarIconView: ImageView? = null
    /** Colonne bouton rond + libellé ; le libellé est piloté séparément. */
    private var acceptButton: View? = null
    private var acceptLabel: TextView? = null
    private var declineButton: View? = null
    private var declineLabel: TextView? = null
    private val pulseAnimators = mutableListOf<ValueAnimator>()
    private var currentCallId: String = ""
    /** Appelant déjà mis en forme par VoipEngine (ex. "Jean (101)"). */
    private var currentCallerId: String = ""
    private val callEndedReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                VoipEngine.ACTION_CALL_ENDED -> {
                    Log.i(TAG, "Received ACTION_CALL_ENDED; closing CallActivity")
                    stopRinging()
                    finish()
                }
                VoipEngine.ACTION_CALL_TERMINATE_REQUESTED -> {
                    Log.i(TAG, "Received ACTION_CALL_TERMINATE_REQUESTED; closing CallActivity")
                    stopRinging()
                    finish()
                }
                VoipConnectionService.ACTION_CALL_ANSWERED -> {
                    // Décroché ailleurs (Android Auto, casque...) : l'écran d'appel n'a plus lieu d'être.
                    Log.i(TAG, "Received ACTION_CALL_ANSWERED; closing CallActivity")
                    stopRinging()
                    finish()
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        currentCallId = intent?.getStringExtra(EXTRA_CALL_ID).orEmpty()
        currentCallerId = intent?.getStringExtra(EXTRA_CALLER_ID).orEmpty()
        lastLaunchAtMs = System.currentTimeMillis()
        Log.i(TAG, "onCreate callId=$currentCallId")
        registerCallEndedReceiver()
        applyLockScreenFlags()
        applySystemBars()
        setContentView(buildContentView())
        if (intent?.getBooleanExtra(EXTRA_AUTO_ANSWER, false) == true && currentCallId.isNotBlank()) {
            // Bouton "Répondre" de la notification d'appel.
            tryAcceptAndOpenMain(currentCallId)
            return
        }
        startRinging()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val nextCallId = intent.getStringExtra(EXTRA_CALL_ID).orEmpty()
        val nextCallerId = intent.getStringExtra(EXTRA_CALLER_ID).orEmpty()
        Log.i(
            TAG,
            "onNewIntent received: prevCallId=$currentCallId nextCallId=$nextCallId prevCallerId=$currentCallerId nextCallerId=$nextCallerId"
        )
        val autoAnswer = intent.getBooleanExtra(EXTRA_AUTO_ANSWER, false)
        if (autoAnswer && nextCallId.isNotEmpty()) {
            // Bouton "Répondre" de la notification alors que l'écran d'appel est déjà ouvert.
            currentCallId = nextCallId
            stopRinging()
            tryAcceptAndOpenMain(nextCallId)
            return
        }
        if (nextCallId.isNotEmpty() && nextCallId == currentCallId) {
            Log.i(TAG, "onNewIntent duplicate callId=$nextCallId ignored")
            return
        }
        Log.i(TAG, "onNewIntent switching callId=$nextCallId")
        if (nextCallId.isNotEmpty()) currentCallId = nextCallId
        if (nextCallerId.isNotEmpty()) currentCallerId = nextCallerId
        acceptButton?.visibility = View.VISIBLE
        declineLabel?.text = "Refuser"
        applyCallerInfo()
        updateAcceptButtonState()
        startRinging()
    }

    override fun onStart() {
        super.onStart()
        isVisible = true
        visibleCallId = currentCallId
        Log.d(TAG, "onStart visibleCallId=$visibleCallId")
    }

    override fun onStop() {
        super.onStop()
        isVisible = false
        visibleCallId = null
        // Don't stop ringing on stop - let it continue in background
        // Only stop when the activity is destroyed
        Log.d(TAG, "onStop")
    }

    override fun onPause() {
        // Don't stop ringing on pause - only on destroy
        // The activity may go to background but we want the ringing to continue
        super.onPause()
    }

    override fun onDestroy() {
        Log.i(TAG, "onDestroy called, stopping ringing")
        pulseAnimators.forEach { it.cancel() }
        pulseAnimators.clear()
        stopRinging()
        isRinging = false
        unregisterCallEndedReceiver()
        super.onDestroy()
    }

    private fun registerCallEndedReceiver() {
        val filter = IntentFilter().apply {
            addAction(VoipEngine.ACTION_CALL_ENDED)
            addAction(VoipEngine.ACTION_CALL_TERMINATE_REQUESTED)
            addAction(VoipConnectionService.ACTION_CALL_ANSWERED)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(callEndedReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            registerReceiver(callEndedReceiver, filter)
        }
    }

    private fun unregisterCallEndedReceiver() {
        try {
            unregisterReceiver(callEndedReceiver)
        } catch (e: IllegalArgumentException) {
            Log.w(TAG, "Call ended receiver already unregistered", e)
        }
    }

    private fun applyLockScreenFlags() {
        // Ensure we appear on top of the lock screen and wake the device.
        window.addFlags(
            WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON or
                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        }
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()

    private fun wrapParams(): LinearLayout.LayoutParams = LinearLayout.LayoutParams(
        LinearLayout.LayoutParams.WRAP_CONTENT,
        LinearLayout.LayoutParams.WRAP_CONTENT
    )

    /**
     * Le dégradé occupe tout l'écran (bord à bord). Sous Android 15 (minimum de l'app),
     * c'est le comportement imposé et les barres système sont transparentes : on ne
     * fixe aucune couleur (Window.setStatusBarColor / setNavigationBarColor sont
     * obsolètes depuis Android 15). On choisit seulement des icônes claires (fond
     * sombre). Les encarts sont gérés dans buildContentView().
     */
    private fun applySystemBars() {
        WindowCompat.getInsetsController(window, window.decorView).apply {
            isAppearanceLightStatusBars = false
            isAppearanceLightNavigationBars = false
        }
    }

    /** "Jean (101)" → ("Jean", "101") ; "101" → ("101", "") ; "" → ("Appel entrant", ""). */
    private fun splitCaller(display: String): Pair<String, String> {
        val value = display.trim()
        if (value.isEmpty()) return "Appel entrant" to ""
        val match = Regex("^(.*\\S)\\s*\\(([^()]+)\\)$").find(value)
        if (match != null) return match.groupValues[1] to match.groupValues[2]
        return value to ""
    }

    /** Initiales du nom ("Jean Dupont" → "JD"), vide si l'appelant n'est qu'un numéro. */
    private fun initialsOf(name: String): String {
        if (name.none { it.isLetter() }) return ""
        return name.split(Regex("\\s+"))
            .mapNotNull { word -> word.firstOrNull { it.isLetter() }?.uppercaseChar() }
            .take(2)
            .joinToString("")
    }

    private fun applyCallerInfo() {
        val (name, number) = splitCaller(currentCallerId)
        titleView?.text = name
        subtitleView?.text = number
        subtitleView?.visibility = if (number.isEmpty()) View.GONE else View.VISIBLE
        val initials = initialsOf(name)
        avatarInitialsView?.text = initials
        avatarInitialsView?.visibility = if (initials.isEmpty()) View.GONE else View.VISIBLE
        avatarIconView?.visibility = if (initials.isEmpty()) View.VISIBLE else View.GONE
    }

    /** Bouton rond coloré avec icône, et son libellé en dessous. */
    private fun buildRoundAction(
        iconRes: Int,
        color: Int,
        label: String,
        onClick: () -> Unit
    ): Pair<LinearLayout, TextView> {
        val size = dp(76)
        val circle = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(color)
        }
        val button = ImageView(this).apply {
            setImageResource(iconRes)
            scaleType = ImageView.ScaleType.CENTER_INSIDE
            setPadding(dp(22), dp(22), dp(22), dp(22))
            background = RippleDrawable(
                ColorStateList.valueOf(Color.argb(70, 255, 255, 255)),
                circle,
                null
            )
            elevation = dp(6).toFloat()
            isClickable = true
            isFocusable = true
            contentDescription = label
            layoutParams = LinearLayout.LayoutParams(size, size)
            setOnClickListener { onClick() }
        }
        val caption = TextView(this).apply {
            text = label
            textSize = 15f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            layoutParams = wrapParams().apply { topMargin = dp(12) }
        }
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            addView(button)
            addView(caption)
        }
        return column to caption
    }

    /** Anneau qui s'agrandit et s'efface en boucle autour de l'avatar. */
    private fun startPulse(ring: View, delayMs: Long) {
        val animator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 2000
            startDelay = delayMs
            repeatCount = ValueAnimator.INFINITE
            interpolator = DecelerateInterpolator()
            addUpdateListener {
                val t = it.animatedValue as Float
                val scale = 1f + 0.55f * t
                ring.scaleX = scale
                ring.scaleY = scale
                ring.alpha = 0.45f * (1f - t)
            }
        }
        ring.alpha = 0f
        animator.start()
        pulseAnimators.add(animator)
    }

    private fun buildContentView(): View {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            background = GradientDrawable(
                GradientDrawable.Orientation.TOP_BOTTOM,
                intArrayOf(Color.parseColor("#1E3A8A"), Color.parseColor("#0B1736"))
            )
        }
        // Marges = barres système (statut en haut, navigation en bas).
        ViewCompat.setOnApplyWindowInsetsListener(root) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars())
            view.setPadding(dp(24) + bars.left, dp(48) + bars.top, dp(24) + bars.right, dp(56) + bars.bottom)
            insets
        }

        // En-tête : "Appel entrant" + nom de l'app
        val header = TextView(this).apply {
            text = "Appel entrant · CelyaVox"
            textSize = 15f
            letterSpacing = 0.04f
            setTextColor(Color.argb(190, 255, 255, 255))
            gravity = Gravity.CENTER
            layoutParams = wrapParams()
        }

        // Zone centrale : avatar animé, nom, numéro
        val center = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f)
        }

        val avatarSize = dp(124)
        val avatarFrame = FrameLayout(this).apply {
            clipChildren = false
            layoutParams = LinearLayout.LayoutParams(dp(200), dp(200)).apply { bottomMargin = dp(20) }
        }
        val rings = List(2) {
            View(this).apply {
                background = GradientDrawable().apply {
                    shape = GradientDrawable.OVAL
                    setColor(Color.WHITE)
                }
                layoutParams = FrameLayout.LayoutParams(avatarSize, avatarSize, Gravity.CENTER)
            }
        }
        val avatar = FrameLayout(this).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#3B5BDB"))
                setStroke(dp(3), Color.argb(90, 255, 255, 255))
            }
            elevation = dp(4).toFloat()
            layoutParams = FrameLayout.LayoutParams(avatarSize, avatarSize, Gravity.CENTER)
        }
        val initials = TextView(this).apply {
            textSize = 42f
            setTextColor(Color.WHITE)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            gravity = Gravity.CENTER
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT
            )
        }
        avatarInitialsView = initials
        val personIcon = ImageView(this).apply {
            setImageResource(R.drawable.ic_call_accept)
            scaleType = ImageView.ScaleType.CENTER_INSIDE
            layoutParams = FrameLayout.LayoutParams(dp(52), dp(52), Gravity.CENTER)
        }
        avatarIconView = personIcon
        avatar.addView(initials)
        avatar.addView(personIcon)
        rings.forEach { avatarFrame.addView(it) }
        avatarFrame.addView(avatar)

        val title = TextView(this).apply {
            textSize = 30f
            setTextColor(Color.WHITE)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            gravity = Gravity.CENTER
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
            layoutParams = wrapParams()
        }
        titleView = title

        val subtitle = TextView(this).apply {
            textSize = 18f
            setTextColor(Color.argb(200, 255, 255, 255))
            gravity = Gravity.CENTER
            layoutParams = wrapParams().apply { topMargin = dp(6) }
        }
        subtitleView = subtitle

        center.addView(avatarFrame)
        center.addView(title)
        center.addView(subtitle)

        // Boutons : Refuser (rouge) à gauche, Répondre (vert) à droite
        val actionsRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
        }

        val (decline, declineCaption) = buildRoundAction(
            R.drawable.ic_call_end,
            Color.parseColor("#E5383B"),
            "Refuser"
        ) { onDeclineClicked() }
        declineButton = decline
        declineLabel = declineCaption

        val (accept, acceptCaption) = buildRoundAction(
            R.drawable.ic_call_accept,
            Color.parseColor("#2FB344"),
            "Répondre"
        ) {
            val callId = currentCallId
            if (callId.isEmpty()) {
                Log.w(TAG, "Accept clicked with empty callId")
            } else {
                stopRinging()
                tryAcceptAndOpenMain(callId)
            }
        }
        acceptButton = accept
        acceptLabel = acceptCaption

        val spacer = View(this).apply {
            layoutParams = LinearLayout.LayoutParams(0, 1, 1f)
        }
        actionsRow.addView(decline)
        actionsRow.addView(spacer)
        actionsRow.addView(accept)
        actionsRow.setPadding(dp(24), 0, dp(24), 0)

        root.addView(header)
        root.addView(center)
        root.addView(actionsRow)

        applyCallerInfo()
        updateAcceptButtonState()
        rings.forEachIndexed { index, ring -> startPulse(ring, index * 1000L) }
        return root
    }

    private fun onDeclineClicked() {
        val callId = currentCallId
        val hasNativeCallId = callId.isNotEmpty()
        if (hasNativeCallId) {
            Log.i(TAG, "Hangup clicked, ending callId=$callId")
            stopRinging()
            VoipConnectionService.silenceRinging(callId)
            CallNotification.cancel(applicationContext)
            val ok = PjsipEngine.instance.hangupCall(callId)
            Log.i(TAG, "Hangup action result callId=$callId ok=$ok")
            sendBroadcast(
                Intent(VoipEngine.ACTION_CALL_TERMINATE_REQUESTED)
                    .setPackage(packageName)
            )
            Log.i(TAG, "Broadcasted ACTION_CALL_TERMINATE_REQUESTED from CallActivity")
        } else {
            Log.i(TAG, "Hangup clicked before native callId; closing CallActivity only")
            stopRinging()
            launchMainActivityInBackground()
        }
        finish()
    }

    private fun startRinging() {
        if (isRinging) {
            return
        }
        // Appel passé par Telecom : la connexion (VoipConnection) sonne déjà.
        if (VoipConnectionService.isRinging(currentCallId)) {
            Log.i(TAG, "Ringing handled by Telecom connection callId=$currentCallId")
            return
        }
        isRinging = true
        val audioManager = getSystemService(AudioManager::class.java)
        // Réglages sonores du téléphone (silencieux / vibreur / NPD / vibrer en sonnerie).
        val decision = RingerPolicy.decide(this)
        if (!decision.playSound && !decision.vibrate) {
            return
        }

        // Set audio mode for incoming call (use NORMAL to allow speaker)
        audioManager.mode = AudioManager.MODE_NORMAL

        // Le volume de sonnerie est celui réglé sur le téléphone (STREAM_RING) :
        // on ne le modifie pas, on joue la sonnerie avec l'usage "ringtone".
        val ringAttrs = RingerPolicy.ringtoneAttributes

        // Request audio focus before playing
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val attrs = ringAttrs
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                .setAudioAttributes(attrs)
                .setAcceptsDelayedFocusGain(false)
                .setOnAudioFocusChangeListener { }
                .build()
            ringFocusRequest = request
            audioManager.requestAudioFocus(request)
        } else {
            @Suppress("DEPRECATION")
            audioManager.requestAudioFocus(
                null,
                AudioManager.STREAM_RING,
                AudioManager.AUDIOFOCUS_GAIN_TRANSIENT
            )
        }

        // Mode vibreur : pas de son, uniquement la vibration ci-dessous.
        if (decision.playSound) try {
            val uri = RingtoneManager.getActualDefaultRingtoneUri(this, RingtoneManager.TYPE_RINGTONE)

            val player = MediaPlayer()
            player.setAudioAttributes(ringAttrs)
            player.setDataSource(this, uri)
            player.isLooping = true
            player.setOnErrorListener { mp, what, extra ->
                false
            }
            player.setOnPreparedListener {
                it.start()
            }
            player.prepareAsync()
            mediaPlayer = player
        } catch (e: Exception) {
            // Fallback to Ringtone if MediaPlayer fails
            try {
                val uri = RingtoneManager.getActualDefaultRingtoneUri(this, RingtoneManager.TYPE_RINGTONE)
                val ring = RingtoneManager.getRingtone(this, uri)
                if (ring != null) {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                        ring.audioAttributes = ringAttrs
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        ring.isLooping = true
                    }
                    ringtone = ring
                    ring.play()
                }
            } catch (e2: Exception) {
                Log.e(TAG, "Fallback Ringtone failed: ${e2.message}", e2)
            }
        }
        
        // Vibration seulement si le téléphone le demande (vibreur ou "vibrer pendant la sonnerie").
        val vib = if (!decision.vibrate) null else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val manager = getSystemService(VibratorManager::class.java)
            manager?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(VIBRATOR_SERVICE) as Vibrator
        }
        vibrator = vib
        if (vib != null && vib.hasVibrator()) {
            val pattern = longArrayOf(0, 500, 500)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                vib.vibrate(VibrationEffect.createWaveform(pattern, 0))
            } else {
                @Suppress("DEPRECATION")
                vib.vibrate(pattern, 0)
            }
        }
    }

    private fun stopRinging() {
        if (!isRinging) {
            return
        }
        isRinging = false
        
        // Stop MediaPlayer
        if (mediaPlayer != null) {
            try {
                if (mediaPlayer!!.isPlaying) {
                    mediaPlayer!!.stop()
                }
                mediaPlayer!!.release()
                mediaPlayer = null
            } catch (e: Exception) {
                Log.w(TAG, "Error stopping MediaPlayer: ${e.message}")
            }
        }
        
        // Stop Ringtone
        ringtone?.stop()
        ringtone = null
        vibrator?.cancel()
        vibrator = null
        
        // Abandon audio focus
        val audioManager = getSystemService(AudioManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            if (ringFocusRequest != null) {
                audioManager.abandonAudioFocusRequest(ringFocusRequest!!)
            }
        } else {
            @Suppress("DEPRECATION")
            audioManager.abandonAudioFocus(null)
        }
        ringFocusRequest = null
    }

    private fun tryAcceptAndOpenMain(callId: String) {
        Log.i(TAG, "Accept clicked, accepting callId=$callId")
        VoipConnectionService.silenceRinging(callId)
        // Même préparation audio que depuis l'app (mode communication, routage, focus) :
        // l'écran d'appel avait mis le mode normal pour la sonnerie.
        val ok = VoipEngine.acceptIncomingCall(applicationContext, callId)
        Log.i(TAG, "Accept action result callId=$callId ok=$ok")
        if (!ok) {
            Log.w(TAG, "Accept failed; keeping CallActivity open for retry")
            // Restart ringing if accept failed
            startRinging()
            updateAcceptButtonState()
            return
        }
        Log.i(TAG, "Launching MainActivity after answer")
        val appIntent = Intent(this@CallActivity, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra(MainActivity.EXTRA_FROM_ACCEPTED_CALL, true)
            putExtra(MainActivity.EXTRA_ACCEPTED_CALL_ID, callId)
        }
        startActivity(appIntent)
        finish()
    }

    private fun launchMainActivityInBackground() {
        try {
            val intent = Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP
                putExtra(MainActivity.EXTRA_BACKGROUND_LAUNCH, true)
            }
            startActivity(intent)
        } catch (e: Exception) {
            Log.w(TAG, "Failed to launch MainActivity in background", e)
        }
    }

    private fun updateAcceptButtonState() {
        val button = acceptButton ?: return
        if (currentCallId.isBlank()) {
            button.isEnabled = false
            button.alpha = 0.45f
            acceptLabel?.text = "Connexion…"
            Log.i(TAG, "Accept disabled: no PJSIP callId yet")
            return
        }
        button.isEnabled = true
        button.alpha = 1f
        acceptLabel?.text = "Répondre"
        Log.i(TAG, "Accept enabled with PJSIP callId=$currentCallId")
    }

    companion object {
        private const val TAG = "CallActivity"
        @Volatile
        var isVisible: Boolean = false
        @Volatile
        var visibleCallId: String? = null
        @Volatile
        var lastLaunchAtMs: Long = 0L
        const val EXTRA_CALL_ID = "callId"
        const val EXTRA_CALLER_ID = "callerId"
        /** Ouvert par le bouton "Répondre" de la notification d'appel : décroche aussitôt. */
        const val EXTRA_AUTO_ANSWER = "autoAnswer"
    }
}

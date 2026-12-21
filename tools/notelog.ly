%% Injected by build_scores.py: logs every note event with its time, pitch and source position,
%% and lays the whole piece out as one long system so the app can scroll it like a ribbon.
#(define (moment->string m)
   (format #f "~a@~a" (ly:moment-main m) (ly:moment-grace m)))

#(define (note-logger context)
   (let ((pending '()) (voice-tie #f))
     (make-engraver
      (listeners
       ((tie-event engraver event) (set! voice-tie #t))
       ((note-event engraver event)
        (set! pending (cons event pending))))
      ((stop-translation-timestep engraver)
       (for-each
        (lambda (ev)
          (let* ((pitch (ly:event-property ev 'pitch))
                 (dur (ly:event-property ev 'duration))
                 (arts (ly:event-property ev 'articulations '()))
                 (tied (or voice-tie
                           (any (lambda (a) (ly:in-event-class? a 'tie-event)) arts)))
                 (loc (ly:input-file-line-char-column (ly:event-property ev 'origin)))
                 (mom (ly:context-current-moment context))
                 (bar (ly:context-property context 'currentBarNumber)))
            (if (ly:pitch? pitch)
                (ly:message "NOTE|~a|~a|~a|~a|~a|~a|~a|~a"
                            (moment->string mom)
                            (ly:moment-main (ly:duration->moment dur))
                            (+ 60 (ly:pitch-semitones pitch))
                            (if tied 1 0)
                            bar
                            (cadr loc) (caddr loc)
                            (ly:context-id context)))))
        pending)
       (set! pending '())
       (set! voice-tie #f)))))

#(define (nh-attrs grob)
   (let* ((ev (event-cause grob))
          (pitch (and ev (ly:event-property ev 'pitch)))
          (mom (grob::when grob)))
     `((class . "nh")
       (data-midi . ,(if (ly:pitch? pitch) (+ 60 (ly:pitch-semitones pitch)) -1))
       (data-t . ,(format #f "~a" (ly:moment-main mom)))
       (data-g . ,(format #f "~a" (ly:moment-grace mom))))))

\layout {
  \context {
    \Voice
    \consists #note-logger
    \override NoteHead.output-attributes = #nh-attrs
  }
}

; entry main (compute)
define void @main() {
bb0:
  %0 = fadd float 0, 0
  %1 = fsub float 0, 0
  %2 = fmul float 0, 0
  %3 = fdiv float 0, 0
  %4 = frem float 0, 0
  %5 = fadd float 0, 0
  %6 = fadd float 0, 0
  %7 = fadd float 0, 0
  %8 = fadd float 0, 0
  %9 = fsub float 0, 0
  %10 = fsub float 0, 0
  %11 = fsub float 0, 0
  %12 = fmul float 0, 0
  %13 = fmul float 0, 0
  %14 = fdiv float 0, 0
  %15 = fdiv float 0, 0
  %16 = frem float 0, 0
  %17 = frem float 0, 0
  %18 = frem float 0, 0
  ret void
}


!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!13}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 4
!9 = !{!0, !0, !0}
!10 = !{!8, !9}
!11 = void ()* @main
!12 = !"main"
!13 = !{!11, !12, null, null, !10}

# Tweak state library ($script:TweakStateLib) is loaded early in 20-core-helpers.ps1 so
# every Start-VdTask runspace (including Quick Boost and Tweaks) shares the same snapshot engine.

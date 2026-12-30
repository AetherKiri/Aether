# StartupFixture names its scratch directories from the clock. Two processes
# can read the same tick and overwrite or delete each other's startup scripts.
# Keep unrelated CTest jobs parallel, including other KiriKiri executables.
if(startup-script-contract_TESTS)
    set_tests_properties(${startup-script-contract_TESTS} PROPERTIES
        RESOURCE_LOCK krkr_startup_scripts)
endif()
